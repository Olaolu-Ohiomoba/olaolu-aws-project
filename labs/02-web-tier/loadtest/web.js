// Lab 2 load test: steady traffic to the web tier while drills run (Phase 5).
// Usage:  k6 run -e TARGET=http://<alb-dns> [-e VUS=10] [-e HOLD=2m] [-e RAMP=30s] [-e P95_MS=500] \
//           --out json=run.json web.js
//         python3 -I servers.py run.json      # which server / AZ answered, per 10 s
// Lab measurement from Olu's laptop over the home internet connection, not a production benchmark.
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter } from 'k6/metrics';

const TARGET = __ENV.TARGET || 'http://localhost:8080';
const VUS = parseInt(__ENV.VUS || '10', 10);
const RAMP = __ENV.RAMP || '30s';
const HOLD = __ENV.HOLD || '2m';
const P95_MS = parseInt(__ENV.P95_MS || '500', 10);

export const options = {
  stages: [
    { duration: RAMP, target: VUS },   // ramp up
    { duration: HOLD, target: VUS },   // steady load (drills happen here)
    { duration: RAMP, target: 0 },     // ramp down
  ],
  thresholds: {
    http_req_failed: ['rate<0.01'],            // under 1% failed requests
    http_req_duration: [`p(95)<${P95_MS}`],    // 95% of requests faster than P95_MS
    checks: ['rate>0.99'],
  },
  summaryTrendStats: ['avg', 'p(50)', 'p(95)', 'p(99)', 'max'],
};

// One data point per response, tagged with the server that answered.
const servedBy = new Counter('served_by');

export default function () {
  const res = http.get(`${TARGET}/`, { timeout: '5s' });
  const ok = check(res, {
    'status 200': (r) => r.status === 200,
    'is the Lab 2 page': (r) => typeof r.body === 'string' && r.body.includes('Lab 2 web tier'),
  });
  if (ok) {
    const m = /instance <b>([^<]+)<\/b> in <b>([^<]+)<\/b>/.exec(res.body);
    servedBy.add(1, { server: m ? `${m[1]} ${m[2]}` : 'unparsed' });
  }
  sleep(0.5);   // think time: each virtual user makes about 2 requests per second
}
