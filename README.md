# Task 6 — Кластеризованное развёртывание приложения-счётчика

Базовый проект: [nzhukov/counter-deploy](https://github.com/nzhukov/counter-deploy)  
Стек: Flask + Redis + Nginx + Docker Compose / Docker Swarm / Kubernetes (k3s)

---

## Структура репозитория

```
.
├── backend/                  # Flask-приложение (источник: counter-deploy)
│   ├── app.py
│   ├── requirements.txt
│   └── wheels/               # Предварительно скачанные Python-пакеты (офлайн-сборка)
├── frontend/                 # Vue 3 SPA (источник: counter-deploy)
├── nginx/
│   └── nginx.conf            # Конфиг балансировщика (upstream из 4 Flask-инстансов)
├── locust/
│   ├── locustfile.py         # Сценарии нагрузочного тестирования
│   ├── run_tests.sh          # Автоматический запуск всех сценариев
│   └── results/
│       ├── single/           # CSV-результаты для 1 инстанса
│       └── cluster/          # CSV-результаты для кластера (4 инстанса)
├── k8s/                      # Конфигурации Kubernetes / k3s
│   ├── namespace.yml
│   ├── configmap.yml
│   ├── redis-master.yml
│   ├── redis-replica.yml
│   ├── app-deployment.yml
│   ├── ingress.yml
│   └── hpa.yml
├── Dockerfile                # Многоэтапная сборка (Node → Python)
├── docker-compose.yml        # Одиночный инстанс (baseline)
├── docker-compose.cluster.yml # 4 Flask + nginx LB + 3 Redis (master + 2 replica)
└── docker-stack.yml          # Docker Swarm stack (4 реплики приложения)
```

---

## Часть 1 — Кластеризованное развёртывание (4 Flask-инстанса)

### Архитектура

```
                  ┌────────────────────────────────────┐
                  │         Nginx (порт 80/81)          │
                  │  upstream round-robin: app1..app4  │
                  └────────┬───────────────────────────┘
          ┌─────────┬──────┴──────┬─────────┐
          ▼         ▼             ▼         ▼
       Flask(1)  Flask(2)     Flask(3)  Flask(4)
          │         │             │         │
          └─────────┴──────┬──────┴─────────┘
                           ▼
                    Redis master (запись)
                    ┌──────┴──────┐
               Redis replica1  Redis replica2
```

### Запуск одиночного инстанса (baseline)

```bash
docker build -t counter-app:latest .
docker compose -p task6 up -d
# приложение доступно на http://localhost:80
```

### Запуск кластера (4 Flask + 3 Redis)

```bash
docker compose -p task6-cluster -f docker-compose.cluster.yml up -d
# приложение доступно на http://localhost:81
```

### Docker Swarm (production-вариант)

```bash
# Инициализация Swarm (только один раз)
docker swarm init

# Сборка и публикация образа
docker build -t counter-app:latest .
# (для Swarm образ должен быть в registry или все узлы должны его иметь локально)

# Деплой стека
docker stack deploy -c docker-stack.yml counter

# Просмотр сервисов
docker service ls
docker service ps counter_app

# Масштабирование
docker service scale counter_app=4

# Откат стека
docker stack rm counter
```

Файл `docker-stack.yml` содержит:
- **4 реплики** Flask-сервиса с ingress-режимом (Swarm routing mesh)
- **1 Redis master** (placement constraint: `node.role == manager`)
- **2 Redis read-replica** (без персистентного хранения)
- rolling update: `parallelism=2`, `order=start-first`

---

## Часть 2 — Нагрузочное тестирование с Locust

### Инструмент

Использован [Locust](https://locust.io) — тот же подход, что и в репозитории  
[spryffee/task5-locust-perftest](https://github.com/spryffee/task5-locust-perftest).

### Сценарии

| Сценарий  | Users | Spawn | Время | User class           | Описание                              |
|-----------|-------|-------|-------|----------------------|---------------------------------------|
| Sanity    | 5     | 2/s   | 30s   | CounterLightUser     | Только GET /api/counter + /api/health |
| Workload  | 20    | 5/s   | 60s   | CounterHeavyUser     | GET + POST increment/decrement (mix)  |
| Stress    | 100   | 20/s  | 60s   | CounterStressUser    | Максимум POST increment               |
| Stability | 30    | 5/s   | 180s  | CounterHeavyUser     | Длительная нагрузка                   |

### Запуск тестов

```bash
# Сначала запустить оба варианта развёртывания:
# Single: docker compose -p task6 up -d                   (порт 80)
# Cluster: docker compose -p task6-cluster -f docker-compose.cluster.yml up -d  (порт 81)

bash locust/run_tests.sh
```

Или вручную через Docker:
```bash
HOST_IP=$(ip addr show | grep "inet " | grep -v "127\.0\." | awk '{print $2}' | cut -d/ -f1 | head -1)

docker run --rm --network host \
  -v $(pwd)/locust:/locust \
  locustio/locust \
  -f /locust/locustfile.py \
  --headless \
  --host "http://${HOST_IP}:81" \
  --users 100 --spawn-rate 20 --run-time 60s \
  --csv /locust/results/cluster/stress \
  --only-summary \
  CounterStressUser
```

---

## Результаты тестирования

### Сценарий 1 — Sanity (5 пользователей, 30s)

| Метрика       | Single (1×Flask) | Cluster (4×Flask) |
|---------------|------------------|--------------------|
| Запросов      | 142              | 146                |
| RPS           | 4.88             | 5.00               |
| Avg latency   | 5 ms             | 6 ms               |
| p50           | 5 ms             | 6 ms               |
| p95           | 8 ms             | 11 ms              |
| p99           | 13 ms            | 14 ms              |
| Ошибки        | 0%               | 0%                 |

При малой нагрузке разницы практически нет — bottleneck отсутствует.

### Сценарий 2 — Workload (20 пользователей, 60s)

| Метрика     | Single  | Cluster |
|-------------|---------|---------|
| RPS (итого) | 38.09   | 38.66   |
| Avg latency | 7 ms    | 7 ms    |
| p50         | 6 ms    | 7 ms    |
| p95         | 17 ms   | 14 ms   |
| p99         | 27 ms   | 21 ms   |
| Ошибки      | 0%      | 0%      |

При нормальной нагрузке RPS примерно одинаков, но хвостовые задержки  
(p95, p99) у кластера **чуть ниже** — за счёт распределения нагрузки.

### Сценарий 3 — Stress (100 пользователей, 60s)

| Метрика     | Single  | Cluster | Улучшение |
|-------------|---------|---------|-----------|
| RPS (итого) | 143.36  | 275.73  | **+92%**  |
| Avg latency | 631 ms  | 239 ms  | **−62%**  |
| p50         | 630 ms  | 230 ms  | **−63%**  |
| p95         | ~870 ms | ~410 ms | **−53%**  |
| p99         | ~920 ms | ~490 ms | **−47%**  |
| Max         | 1037 ms | 614 ms  | **−41%**  |
| Ошибки      | 0%      | 0%      | —         |

```
Stress test — POST /api/counter/increment:

Пропускная способность:
  Single:  ~114 RPS
  Cluster: ~221 RPS   (+94%)

p50 latency:
  Single:  630 ms
  Cluster: 230 ms     (−63%)
```

### Сценарий 4 — Stability (30 пользователей, 180s)

| Метрика     | Single  | Cluster |
|-------------|---------|---------|
| RPS (итого) | 57.78   | 58.21   |
| Avg latency | 9 ms    | 8 ms    |
| p50         | 8 ms    | 7 ms    |
| p95         | 21 ms   | 16 ms   |
| p99         | 38 ms   | 23 ms   |
| Ошибки      | 0%      | 0%      |

Оба варианта полностью стабильны на протяжении 3 минут.

### Вывод по нагрузочному тестированию

**Кластеризация статистически подтверждается только при стрессовой нагрузке.**

При нормальной и умеренной нагрузке (до 30 пользователей) разница минимальна —  
bottleneck находится в Redis или сети, а не в Flask-воркерах.

При 100 пользователях кластер (4×Flask) показывает:
- **+92% RPS** (275 vs 143 запросов/с)
- **−62% средней задержки** (239 ms vs 631 ms)
- **0% ошибок** (оба варианта)

Это соответствует теоретическому ожиданию: 4 инстанса Flask с `--workers 2`  
= 8 параллельных воркеров против 2 у единственного инстанса.  
Узкое место переместилось на Redis.

---

## Часть 3 — Особенности реплицированного Redis

### Почему Redis в Swarm требует особого внимания

В данном приложении Redis используется как **единственный источник истины** для значения счётчика. Операции `INCR`/`DECR` в Redis атомарны, поэтому **счётчик не «раздваивается»** при нескольких Flask-инстансах — это главное преимущество Redis как shared state.

### Топология: master + 2 replica

```
redis-master (читать + писать)
    ├── redis-replica1 (только чтение)
    └── redis-replica2 (только чтение)
```

### Особенности и проблемы

#### 1. Реплики доступны только на чтение

Все `write`-операции (`SET`, `INCR`, `DECR`) в приложении направлены на `redis-master`.  
Реплики принимают только команды `GET`, `LRANGE` и т.д.  
**Текущее приложение** (`app.py`) подключается только к `redis-master` — реплики  
не используются напрямую. Чтобы читать с реплик, нужно явно менять подключение.

#### 2. Репликация асинхронная (eventual consistency)

После записи на мастер данные появляются на репликах **не мгновенно** (обычно  
< 1 мс на localhost, но при сетевом разделении — задержка может расти).  
Если читать с реплики сразу после записи — можно получить устаревшее значение  
(проблема **stale reads**).

#### 3. Нет автоматического failover

Если `redis-master` упадёт:
- Реплики продолжат работать как read-only
- Запись станет невозможна
- Flask-инстансы будут получать `ConnectionError` при попытке `INCR`/`DECR`

Docker Swarm сам по себе не умеет «продвигать» реплику в мастеры.

#### 4. Решения проблемы failover

| Решение              | Плюсы                                  | Минусы                          |
|----------------------|----------------------------------------|---------------------------------|
| **Redis Sentinel**   | Автоматический failover, встроен в Redis | Нужны 3+ Sentinel-процесса     |
| **Redis Cluster**    | Шардирование + auto-failover           | Приложение должно поддерживать cluster-mode |
| **Managed Redis**    | AWS ElastiCache, GCP Memorystore — из коробки | Платно, только в облаке  |
| **Один мастер + backup** | Просто, достаточно для многих задач | Нет HA                         |

#### 5. Рекомендация для production

Для `counter-deploy` с его простой логикой достаточно:
1. **Redis Sentinel** — 1 master + 2 sentinel + 2 replica  
   Sentinel автоматически выберет новый мастер при сбое и обновит конфиг
2. Обновить `app.py` для подключения через `redis.sentinel.Sentinel`

Пример подключения через Sentinel:
```python
from redis.sentinel import Sentinel

sentinel = Sentinel(
    [('redis-sentinel-1', 26379), ('redis-sentinel-2', 26379)],
    socket_timeout=0.1
)
master = sentinel.master_for('mymaster', socket_timeout=0.1)
slave  = sentinel.slave_for('mymaster', socket_timeout=0.1)
```

---

## Часть 4 — Kubernetes (k3s) vs Docker Swarm

### Сравнительная таблица

| Критерий                  | Docker Swarm                        | Kubernetes (k3s)                     |
|---------------------------|-------------------------------------|--------------------------------------|
| Сложность настройки       | Низкая (`docker swarm init`)        | Средняя (`curl ... \| sh`)           |
| Декларативные манифесты   | `docker-stack.yml` (Compose v3)     | Отдельные YAML для каждого ресурса   |
| Масштабирование           | `docker service scale`              | `kubectl scale` или HPA              |
| Автоскейлинг              | Нет (вручную)                       | HPA по CPU/RAM                       |
| Rolling update            | Да                                  | Да (RollingUpdate strategy)          |
| Health checks             | HEALTHCHECK в Dockerfile            | readinessProbe + livenessProbe       |
| Service discovery         | DNS через overlay network           | kube-dns / CoreDNS                   |
| Ingress / LB              | Routing mesh (встроен)              | Traefik (k3s default)                |
| StatefulSet               | Нет                                 | Да (для Redis master)                |
| Persistent volumes        | Docker volumes (базово)             | PVC + StorageClass                   |
| Secrets / ConfigMap       | Docker secrets                      | Secrets + ConfigMap                  |
| Мониторинг                | Сторонний (Portainer и т.д.)        | Prometheus / Grafana (экосистема)    |
| Подходит для              | Малые/средние деплои, простота      | Сложные production-системы           |

### Ключевые отличия в работе

1. **Stateful компоненты (Redis):**  
   Swarm не имеет `StatefulSet` — нет гарантированных имён подов (`redis-master-0`),  
   нет привязки хранилища к конкретной реплике. В Kubernetes `StatefulSet` решает  
   это через `volumeClaimTemplates`.

2. **Автоскейлинг:**  
   Kubernetes HPA автоматически меняет число реплик на основе метрик CPU/RAM.  
   В Swarm масштабирование только ручное.

3. **Namespace isolation:**  
   В Kubernetes все ресурсы изолированы в namespace `counter`, что удобно  
   для многопроектных кластеров. В Swarm нет такой изоляции.

4. **Богатая экосистема:**  
   Kubernetes имеет Helm, Operator Framework, Argo CD, Prometheus Operator и т.д.  
   Docker Swarm — более монолитное решение.

### Пример конфигурации k3s (полный набор)

> Файлы находятся в папке `k8s/`. Применить все:
> ```bash
> kubectl apply -f k8s/
> ```

#### k8s/namespace.yml

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: counter
```

#### k8s/configmap.yml

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: counter-config
  namespace: counter
data:
  REDIS_HOST: "redis-master"
  REDIS_PORT: "6379"
  REDIS_DB: "0"
  PORT: "8000"
  FLASK_ENV: "production"
```

#### k8s/redis-master.yml — StatefulSet (master Redis)

```yaml
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: redis-master
  namespace: counter
spec:
  serviceName: redis-master
  replicas: 1
  selector:
    matchLabels:
      app: redis
      role: master
  template:
    metadata:
      labels:
        app: redis
        role: master
    spec:
      containers:
        - name: redis
          image: redis:7-alpine
          command: ["redis-server", "--save", "60", "1", "--appendonly", "yes"]
          ports:
            - containerPort: 6379
          volumeMounts:
            - name: redis-data
              mountPath: /data
          readinessProbe:
            exec:
              command: ["redis-cli", "ping"]
            initialDelaySeconds: 5
            periodSeconds: 5
  volumeClaimTemplates:
    - metadata:
        name: redis-data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 1Gi
---
apiVersion: v1
kind: Service
metadata:
  name: redis-master
  namespace: counter
spec:
  selector:
    app: redis
    role: master
  ports:
    - port: 6379
  clusterIP: None   # headless service для StatefulSet
```

#### k8s/redis-replica.yml — 2 read-replicas

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: redis-replica
  namespace: counter
spec:
  replicas: 2
  selector:
    matchLabels:
      app: redis
      role: replica
  template:
    metadata:
      labels:
        app: redis
        role: replica
    spec:
      containers:
        - name: redis
          image: redis:7-alpine
          command:
            - redis-server
            - "--replicaof"
            - "redis-master"
            - "6379"
            - "--save"
            - ""
            - "--appendonly"
            - "no"
          readinessProbe:
            exec:
              command: ["redis-cli", "ping"]
            initialDelaySeconds: 5
            periodSeconds: 5
```

#### k8s/app-deployment.yml — 4 реплики Flask

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: counter-app
  namespace: counter
spec:
  replicas: 4
  selector:
    matchLabels:
      app: counter-app
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 1
      maxSurge: 1
  template:
    metadata:
      labels:
        app: counter-app
    spec:
      containers:
        - name: app
          image: counter-app:latest
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: 8000
          envFrom:
            - configMapRef:
                name: counter-config
          resources:
            requests:
              cpu: "100m"
              memory: "64Mi"
            limits:
              cpu: "500m"
              memory: "256Mi"
          readinessProbe:
            httpGet:
              path: /api/health
              port: 8000
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /api/health
              port: 8000
            initialDelaySeconds: 15
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: counter-app
  namespace: counter
spec:
  selector:
    app: counter-app
  ports:
    - port: 80
      targetPort: 8000
```

#### k8s/ingress.yml — Traefik Ingress (k3s default)

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: counter-ingress
  namespace: counter
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web
spec:
  rules:
    - host: counter.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: counter-app
                port:
                  number: 80
```

#### k8s/hpa.yml — HorizontalPodAutoscaler

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: counter-app-hpa
  namespace: counter
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: counter-app
  minReplicas: 4
  maxReplicas: 16
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
```

### Развёртывание на k3s

```bash
# 1. Установить k3s (single-node)
curl -sfL https://get.k3s.io | sh -

# 2. Скопировать kubeconfig
mkdir -p ~/.kube
sudo cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
sudo chown $USER ~/.kube/config

# 3. Импортировать образ в k3s (нет внешнего registry)
docker save counter-app:latest | sudo k3s ctr images import -

# 4. Применить манифесты
kubectl apply -f k8s/

# 5. Проверить состояние
kubectl get all -n counter

# 6. Добавить counter.local в /etc/hosts
echo "127.0.0.1 counter.local" | sudo tee -a /etc/hosts

# 7. Открыть в браузере
# http://counter.local
```

### Что изменится при переходе с Swarm на Kubernetes

1. **Вместо `docker-stack.yml`** появляются отдельные YAML-манифесты для каждого типа ресурса (Deployment, Service, ConfigMap, Ingress, HPA).

2. **Redis master** переходит из обычного Swarm-сервиса в **StatefulSet** — получает стабильное имя `redis-master-0`, гарантированный PVC, упорядоченный старт/стоп.

3. **Load balancing** обеспечивает встроенный Kubernetes Service (kube-proxy / iptables rules), а не routing mesh Swarm. Traefik обрабатывает ingress-трафик.

4. **HPA** автоматически масштабирует Flask-инстансы от 4 до 16 реплик при превышении 70% CPU.

5. **Гранулярный контроль ресурсов** — `resources.requests/limits` на уровне каждого контейнера, а не сервиса.

6. **Readiness/Liveness probes** позволяют Kubernetes автоматически убирать нездоровые поды из балансировки ещё до того, как они начнут отдавать ошибки.

---

## Итоги

| Вопрос                                               | Ответ                                                                                    |
|------------------------------------------------------|------------------------------------------------------------------------------------------|
| Изменился ли потенциал обработки запросов?           | **Да**: +92% RPS и −62% latency при стресс-тесте (100 users)                            |
| При каком уровне нагрузки это заметно?               | При 100+ конкурентных пользователях; при ≤20 — разница < 5%                             |
| Есть ли особенности у реплицированного Redis?        | **Да**: асинхронная репликация (stale reads), нет auto-failover без Sentinel/Cluster     |
| Пути решения проблем Redis в кластере?               | Redis Sentinel (failover) или Redis Cluster (sharding + failover)                       |
| Что изменится при переходе на Kubernetes?            | Stateful Redis (StatefulSet + PVC), HPA autoscaling, более богатая экосистема           |
