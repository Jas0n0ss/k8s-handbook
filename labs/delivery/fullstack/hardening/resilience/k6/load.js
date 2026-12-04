import http from 'k6/http';
import { check, sleep } from 'k6';

export const options = {
  scenarios: {
    orders: {
      executor: 'constant-arrival-rate',
      rate: 20,
      timeUnit: '1s',
      duration: '2m',
      preAllocatedVUs: 20,
      maxVUs: 100,
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<800'],
  },
};

const BASE = __ENV.BASE_URL || 'http://web.shop.svc.cluster.local:8080';

export default function () {
  const key = `k6-${__VU}-${__ITER}-${Date.now()}`;
  const payload = JSON.stringify({
    sku: 'SKU-001',
    qty: 1,
    amount: 299,
  });
  const res = http.post(`${BASE}/api/orders`, payload, {
    headers: {
      'Content-Type': 'application/json',
      'Idempotency-Key': key,
    },
  });
  check(res, {
    'created or stock conflict': (r) => r.status === 201 || r.status === 409,
  });
  sleep(1);
}
