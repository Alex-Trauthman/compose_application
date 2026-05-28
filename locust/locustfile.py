import random
from locust import HttpUser, task, between

class SDUser(HttpUser):
    wait_time = between(1, 2)

    @task(3)
    def get_dados(self):
        """Simulates users reading data from the replicas."""
        with self.client.get("/dados", catch_response=True) as response:
            if response.status_code == 200:
                data = response.json()
                if "records" in data and "app_id" in data:
                    response.success()
                else:
                    response.failure("Response missing expected fields")
            else:
                response.failure(f"Status code: {response.status_code}")

    @task(1)
    def post_dados(self):
        """Simulates users writing data to the master."""
        nome_aleatorio = random.choice(["Alex", "Leonardo", "Mailson", "Unitins", "Bot-Test"])
        compartilhar = random.choice([True, False])
        payload = {
            "nome": nome_aleatorio,
            "data": f"Mensagem de teste de carga - {random.randint(1000, 9999)}",
            "aceita_compartilhar": compartilhar
        }
        with self.client.post("/dados", json=payload, catch_response=True) as response:
            if response.status_code == 200:
                data = response.json()
                if "record" in data and data.get("processed_by_db") == "master":
                    response.success()
                else:
                    response.failure("Response missing expected fields or not processed by master")
            else:
                response.failure(f"Status code: {response.status_code}")

    @task(1)
    def health_check(self):
        """Simulates health check requests."""
        self.client.get("/health")
