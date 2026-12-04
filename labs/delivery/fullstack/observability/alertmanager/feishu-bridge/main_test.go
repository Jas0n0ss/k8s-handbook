package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"strings"
	"testing"
)

func TestSign(t *testing.T) {
	got := sign("1700000000", "secret")
	mac := hmac.New(sha256.New, []byte("1700000000\nsecret"))
	mac.Write(nil)
	want := base64.StdEncoding.EncodeToString(mac.Sum(nil))
	if got != want {
		t.Fatalf("sign mismatch: %s != %s", got, want)
	}
}

func TestBuildMessageFiring(t *testing.T) {
	msg := buildMessage(alertPayload{
		Status: "firing",
		Alerts: []alert{{
			Status:      "firing",
			Labels:      map[string]string{"alertname": "ShopOrderHighErrorRate", "namespace": "shop", "pod": "order-service-abc"},
			Annotations: map[string]string{"summary": "5xx 超过 5%", "description": "检查依赖"},
		}},
		CommonLabels: map[string]string{"alertname": "ShopOrderHighErrorRate"},
	}, "")

	if msg.Card.Header.Template != "red" {
		t.Fatalf("want red header, got %s", msg.Card.Header.Template)
	}
	if !strings.Contains(msg.Card.Header.Title.Content, "ShopOrderHighErrorRate") {
		t.Fatalf("title missing alert name: %s", msg.Card.Header.Title.Content)
	}
	if msg.MsgType != "interactive" || msg.Sign != "" {
		t.Fatalf("unexpected message: %+v", msg)
	}
}

func TestBuildMessageResolvedWithSign(t *testing.T) {
	msg := buildMessage(alertPayload{Status: "resolved"}, "topsecret")
	if msg.Card.Header.Template != "green" {
		t.Fatalf("want green header, got %s", msg.Card.Header.Template)
	}
	if msg.Timestamp == "" || msg.Sign == "" {
		t.Fatalf("expected signature when secret set: %+v", msg)
	}
}
