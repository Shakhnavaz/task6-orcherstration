"""
Locust load tests for counter-deploy application.

Scenarios:
  - CounterLightUser  : GET /api/counter only (read-heavy, sanity)
  - CounterHeavyUser  : mixed GET + POST increment/decrement (write-heavy, workload)
  - CounterStressUser : rapid fire increment (stress)
"""

from locust import HttpUser, task, between, constant_pacing


# ─── Light user: reads only ───────────────────────────────────────────────────
class CounterLightUser(HttpUser):
    """Simulates a user who only reads the counter value."""
    wait_time = between(0.5, 1.5)

    @task(1)
    def get_counter(self):
        self.client.get("/api/counter", name="/api/counter [GET]")

    @task(1)
    def health_check(self):
        self.client.get("/api/health", name="/api/health [GET]")


# ─── Heavy user: mixed read + write ───────────────────────────────────────────
class CounterHeavyUser(HttpUser):
    """Simulates a user who reads and increments the counter."""
    wait_time = between(0.2, 0.8)

    @task(3)
    def increment(self):
        self.client.post(
            "/api/counter/increment",
            name="/api/counter/increment [POST]"
        )

    @task(1)
    def get_counter(self):
        self.client.get("/api/counter", name="/api/counter [GET]")

    @task(1)
    def decrement(self):
        self.client.post(
            "/api/counter/decrement",
            name="/api/counter/decrement [POST]"
        )


# ─── Stress user: maximum write throughput ────────────────────────────────────
class CounterStressUser(HttpUser):
    """Stress test: hammers POST /api/counter/increment as fast as possible."""
    wait_time = constant_pacing(0.1)   # target 10 req/s per user

    @task(4)
    def increment(self):
        self.client.post(
            "/api/counter/increment",
            name="/api/counter/increment [POST]"
        )

    @task(1)
    def get_counter(self):
        self.client.get("/api/counter", name="/api/counter [GET]")
