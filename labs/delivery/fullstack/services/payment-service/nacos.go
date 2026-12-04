package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// nacosRegistration 用 Nacos OpenAPI 完成注册与心跳。
// 不用 SDK 是为了让「注册中心到底做了什么」在代码里看得见。
type nacosRegistration struct {
	BaseURL   string
	Namespace string
	Service   string
	IP        string
	Port      int
	Metadata  map[string]string
	client    http.Client
}

func (n *nacosRegistration) httpClient() *http.Client {
	if n.client.Timeout == 0 {
		n.client.Timeout = 5 * time.Second
	}
	return &n.client
}

func (n *nacosRegistration) Register(ctx context.Context) error {
	meta, _ := json.Marshal(n.Metadata)
	form := url.Values{}
	form.Set("serviceName", n.Service)
	form.Set("ip", n.IP)
	form.Set("port", strconv.Itoa(n.Port))
	form.Set("namespaceId", n.Namespace)
	form.Set("groupName", "DEFAULT_GROUP")
	form.Set("ephemeral", "true")
	form.Set("weight", "1")
	form.Set("metadata", string(meta))

	req, err := http.NewRequestWithContext(ctx, http.MethodPost,
		strings.TrimRight(n.BaseURL, "/")+"/nacos/v1/ns/instance", strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := n.httpClient().Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("nacos register: %s: %s", resp.Status, string(body))
	}
	return nil
}

func (n *nacosRegistration) Heartbeat(ctx context.Context, every time.Duration) {
	ticker := time.NewTicker(every)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if err := n.beat(ctx); err != nil {
				slog.Warn("nacos heartbeat failed", "err", err)
			}
		}
	}
}

func (n *nacosRegistration) beat(ctx context.Context) error {
	beat, _ := json.Marshal(map[string]any{
		"ip":          n.IP,
		"port":        n.Port,
		"serviceName": n.Service,
		"cluster":     "DEFAULT",
		"weight":      1,
		"metadata":    n.Metadata,
	})
	q := url.Values{}
	q.Set("serviceName", n.Service)
	q.Set("namespaceId", n.Namespace)
	q.Set("groupName", "DEFAULT_GROUP")
	q.Set("beat", string(beat))

	req, err := http.NewRequestWithContext(ctx, http.MethodPut,
		strings.TrimRight(n.BaseURL, "/")+"/nacos/v1/ns/instance/beat?"+q.Encode(), nil)
	if err != nil {
		return err
	}
	resp, err := n.httpClient().Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("nacos beat: %s", resp.Status)
	}
	return nil
}

func (n *nacosRegistration) Deregister(ctx context.Context) {
	q := url.Values{}
	q.Set("serviceName", n.Service)
	q.Set("ip", n.IP)
	q.Set("port", strconv.Itoa(n.Port))
	q.Set("namespaceId", n.Namespace)
	q.Set("groupName", "DEFAULT_GROUP")
	q.Set("ephemeral", "true")

	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodDelete,
		strings.TrimRight(n.BaseURL, "/")+"/nacos/v1/ns/instance?"+q.Encode(), nil)
	if err != nil {
		return
	}
	resp, err := n.httpClient().Do(req)
	if err == nil {
		resp.Body.Close()
	}
}

// fetchNacosConfig 读取 properties 格式配置，逐行回调。
func fetchNacosConfig(ctx context.Context, base, namespace, dataID string, apply func(k, v string)) error {
	q := url.Values{}
	q.Set("dataId", dataID)
	q.Set("group", "DEFAULT_GROUP")
	if namespace != "public" {
		q.Set("tenant", namespace)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet,
		strings.TrimRight(base, "/")+"/nacos/v1/cs/configs?"+q.Encode(), nil)
	if err != nil {
		return err
	}
	client := &http.Client{Timeout: 5 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusNoContent {
		return fmt.Errorf("config %s not found", dataID)
	}
	if resp.StatusCode >= 300 {
		return fmt.Errorf("nacos config: %s", resp.Status)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return err
	}
	scanner := bufio.NewScanner(bytes.NewReader(body))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "!") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		apply(strings.TrimSpace(k), strings.TrimSpace(v))
	}
	return scanner.Err()
}
