package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestValidate(t *testing.T) {
	cfg := config{maxAmount: 1000, currency: "CNY"}
	cases := []struct {
		name    string
		req     chargeRequest
		wantErr string
	}{
		{"ok", chargeRequest{OrderID: "o-1", Amount: 10, Currency: "CNY"}, ""},
		{"missing order", chargeRequest{Amount: 10, Currency: "CNY"}, "orderId"},
		{"zero amount", chargeRequest{OrderID: "o-1", Amount: 0, Currency: "CNY"}, "positive"},
		{"over limit", chargeRequest{OrderID: "o-1", Amount: 1001, Currency: "CNY"}, "exceeds limit"},
		{"bad currency", chargeRequest{OrderID: "o-1", Amount: 10, Currency: "USD"}, "unsupported currency"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			err := validate(tc.req, cfg)
			if tc.wantErr == "" {
				if err != nil {
					t.Fatalf("unexpected error: %v", err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("want error containing %q, got %v", tc.wantErr, err)
			}
		})
	}
}

func TestChargeIdempotentWithoutRedis(t *testing.T) {
	s := &server{cfg: config{maxAmount: 1000, currency: "CNY"}}

	body := `{"orderId":"o-42","amount":88.5,"currency":"CNY"}`
	first := httptest.NewRecorder()
	s.handleCharge(first, httptest.NewRequest(http.MethodPost, "/charge", strings.NewReader(body)))
	if first.Code != http.StatusOK {
		t.Fatalf("first charge status = %d, body = %s", first.Code, first.Body.String())
	}

	var r1 chargeResponse
	if err := json.Unmarshal(first.Body.Bytes(), &r1); err != nil {
		t.Fatal(err)
	}
	if r1.TxID == "" || r1.Duplicate {
		t.Fatalf("unexpected first response: %+v", r1)
	}

	second := httptest.NewRecorder()
	s.handleCharge(second, httptest.NewRequest(http.MethodPost, "/charge", strings.NewReader(body)))
	var r2 chargeResponse
	if err := json.Unmarshal(second.Body.Bytes(), &r2); err != nil {
		t.Fatal(err)
	}
	if !r2.Duplicate || r2.TxID != r1.TxID {
		t.Fatalf("second call should be duplicate with same tx, got %+v", r2)
	}
}

func TestChargeDeclined(t *testing.T) {
	s := &server{cfg: config{maxAmount: 1000, currency: "CNY", failRate: 1}}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/charge",
		strings.NewReader(`{"orderId":"o-9","amount":20,"currency":"CNY"}`))
	s.handleCharge(rec, req)
	if rec.Code != http.StatusPaymentRequired {
		t.Fatalf("status = %d, want 402", rec.Code)
	}
}
