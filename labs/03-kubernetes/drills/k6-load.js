// k6 load for the Lab 3 drills (Phase 6). Runs inside the cluster, in the load-test
// namespace, against the web Service (the only flow its NetworkPolicy allows).
// A constant arrival rate: k6 starts RATE requests per second whatever the response time,
// so a slow or failing app shows up as errors and latency, not as a lower request count.
// Every failed request is printed with a UTC timestamp, so a drill can line errors up with
// what the cluster was doing (pods replaced, job killed, rollback).
import http from 'k6/http';
import { check } from 'k6';

const TARGET = __ENV.TARGET || 'http://web.team-web.svc.cluster.local/';

export const options = {
  scenarios: {
    steady: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 20),
      timeUnit: '1s',
      duration: __ENV.DURATION || '60s',
      preAllocatedVUs: 20,
      maxVUs: 100,
    },
  },
  // Lab threshold: the drill "passes" for users if fewer than 1% of requests fail.
  thresholds: { http_req_failed: ['rate<0.01'] },
  summaryTrendStats: ['avg', 'p(95)', 'p(99)', 'max'],
};

export default function () {
  const res = http.get(TARGET, { timeout: '5s' });
  const ok = check(res, { 'status 200': (r) => r.status === 200 });
  if (!ok) {
    console.log(`${new Date().toISOString()} FAIL status=${res.status} error=${res.error || '-'}`);
  }
}
