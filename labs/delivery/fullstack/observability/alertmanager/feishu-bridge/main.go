package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

// Alertmanager 发过来的最小字段集。
type alertPayload struct {
	Status       string            `json:"status"`
	Alerts       []alert           `json:"alerts"`
	GroupLabels  map[string]string `json:"groupLabels"`
	CommonLabels map[string]string `json:"commonLabels"`
	ExternalURL  string            `json:"externalURL"`
}

type alert struct {
	Status      string            `json:"status"`
	Labels      map[string]string `json:"labels"`
	Annotations map[string]string `json:"annotations"`
	StartsAt    time.Time         `json:"startsAt"`
	EndsAt      time.Time         `json:"endsAt"`
}

type feishuCard struct {
	Config feishuConfig  `json:"config"`
	Header feishuHeader  `json:"header"`
	Elems  []interface{} `json:"elements"`
}

type feishuConfig struct {
	WideScreen bool `json:"wide_screen_mode"`
}

type feishuHeader struct {
	Template string       `json:"template"`
	Title    feishuTextKV `json:"title"`
}

type feishuTextKV struct {
	Tag     string `json:"tag"`
	Content string `json:"content"`
}

type feishuDiv struct {
	Tag  string       `json:"tag"`
	Text feishuTextKV `json:"text"`
}

type feishuNote struct {
	Tag      string         `json:"tag"`
	Elements []feishuTextKV `json:"elements"`
}

type feishuMessage struct {
	Timestamp string     `json:"timestamp,omitempty"`
	Sign      string     `json:"sign,omitempty"`
	MsgType   string     `json:"msg_type"`
	Card      feishuCard `json:"card"`
}

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))

	webhook := os.Getenv("FEISHU_WEBHOOK")
	if webhook == "" {
		log.Error("FEISHU_WEBHOOK is required")
		os.Exit(1)
	}
	secret := os.Getenv("FEISHU_SECRET")

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("POST /webhook", func(w http.ResponseWriter, r *http.Request) {
		body, err := io.ReadAll(io.LimitReader(r.Body, 2<<20))
		if err != nil {
			http.Error(w, "read body", http.StatusBadRequest)
			return
		}
		var payload alertPayload
		if err := json.Unmarshal(body, &payload); err != nil {
			http.Error(w, "invalid payload", http.StatusBadRequest)
			return
		}
		if r.URL.Query().Get("severity") == "critical" {
			if payload.CommonLabels == nil {
				payload.CommonLabels = map[string]string{}
			}
			payload.CommonLabels["severity"] = "critical"
		}

		msg := buildMessage(payload, secret)
		if err := send(webhook, msg); err != nil {
			log.Error("feishu send failed", "err", err)
			http.Error(w, err.Error(), http.StatusBadGateway)
			return
		}
		log.Info("alert forwarded", "status", payload.Status, "alerts", len(payload.Alerts))
		w.WriteHeader(http.StatusNoContent)
	})

	srv := &http.Server{Addr: ":" + env("PORT", "8080"), Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Info("feishu bridge listening", "addr", srv.Addr)
	if err := srv.ListenAndServe(); err != nil {
		log.Error("bridge exited", "err", err)
	}
}

func buildMessage(p alertPayload, secret string) feishuMessage {
	firing := 0
	for _, a := range p.Alerts {
		if a.Status == "firing" {
			firing++
		}
	}
	color := "green"
	if firing > 0 {
		color = "red"
	}
	title := fmt.Sprintf("[%s] %d 条告警", strings.ToUpper(p.Status), firing)
	if name := p.CommonLabels["alertname"]; name != "" {
		title = fmt.Sprintf("[%s] %s", strings.ToUpper(p.Status), name)
	}

	lines := make([]string, 0, len(p.Alerts)*2)
	for _, a := range p.Alerts {
		name := a.Labels["alertname"]
		summary := a.Annotations["summary"]
		desc := a.Annotations["description"]
		lines = append(lines, fmt.Sprintf("**%s** · `%s`", name, a.Status))
		if summary != "" {
			lines = append(lines, summary)
		}
		if desc != "" {
			lines = append(lines, desc)
		}
		if ns := a.Labels["namespace"]; ns != "" {
			lines = append(lines, fmt.Sprintf("namespace: `%s` · pod: `%s`", ns, a.Labels["pod"]))
		}
	}

	msg := feishuMessage{
		MsgType: "interactive",
		Card: feishuCard{
			Config: feishuConfig{WideScreen: true},
			Header: feishuHeader{Template: color, Title: feishuTextKV{Tag: "plain_text", Content: title}},
			Elems: []interface{}{
				feishuDiv{Tag: "div", Text: feishuTextKV{Tag: "lark_md", Content: strings.Join(lines, "\n")}},
				feishuNote{Tag: "note", Elements: []feishuTextKV{
					{Tag: "plain_text", Content: "Alertmanager · k8s-handbook shop"},
				}},
			},
		},
	}
	if secret != "" {
		ts := strconv.FormatInt(time.Now().Unix(), 10)
		msg.Timestamp = ts
		msg.Sign = sign(ts, secret)
	}
	return msg
}

// 飞书自定义机器人签名：key = timestamp + "\n" + secret，message 为空。
func sign(timestamp, secret string) string {
	mac := hmac.New(sha256.New, []byte(timestamp+"\n"+secret))
	mac.Write(nil)
	return base64.StdEncoding.EncodeToString(mac.Sum(nil))
}

func send(webhook string, msg feishuMessage) error {
	body, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Post(webhook, "application/json", bytes.NewReader(body))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		detail, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("feishu returned %s: %s", resp.Status, string(detail))
	}
	return nil
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
