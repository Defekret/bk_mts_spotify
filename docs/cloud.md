# Облачные ресурсы и состояние Terraform

Для [расчётов ДЗ 3](3-platform.md) я взяла европейскую часть системы. В AWS `eu-central-1` работают два отдельных кластера EKS 1.34. В dev по одному узлу в зонах a и b, в prod по 13 в a, b и c. В `eu-west-1` для prod есть резерв данных. Переключение приложений на второй кластер и глобальная маршрутизация остаются за пределами этой конфигурации.

## Локальная проверка

Из корня репозитория команды ниже проверяют [облачные ресурсы](../infra/terraform). Для них достаточно Terraform ≥1.11 и доступа к реестру провайдеров. Во время `test` Terraform подставляет заглушки AWS и ClickHouse и строит план в памяти. Тест сверяет число узлов, распределение брокеров и наличие резервных копий. Он не обращается к облачным API и не проверяет квоты, доступность конкретных версий в регионе или производительность.

```powershell
terraform -chdir=infra/terraform fmt -recursive -check
terraform -chdir=infra/terraform init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra/terraform validate
terraform -chdir=infra/terraform test "-var-file=envs/dev.tfvars"
terraform -chdir=infra/terraform test "-var-file=envs/prod.tfvars"
```

## Сеть и подключение

В [VPC](../infra/terraform/network.tf) поды и базы находятся в частных подсетях. Для исходящих соединений в каждой основной зоне есть NAT Gateway. В S3 запросы идут через VPC endpoint. В prod VPC двух регионов связаны через peering. Доступ к API EKS закрыт снаружи.

У Service шлюза Istio задан тип `LoadBalancer` и аннотация `aws-load-balancer-type: nlb`. [Встроенный контроллер AWS](https://docs.aws.amazon.com/eks/latest/best-practices/load-balancing.html) создаёт NLB в публичных подсетях с тегом `kubernetes.io/role/elb`, выделяет адреса и открывает доступ к NodePort и проверкам здоровья. Для учебного стенда на входе оставлен HTTP. Для работы с реальными данными нужен HTTPS с сертификатом.

[Terraform](../infra/terraform/eks.tf) подключает Metrics Server для HPA и EBS CSI через EKS Pod Identity для томов Prometheus. Предполагается, что роль [OpenSearch для доступа к VPC](https://docs.aws.amazon.com/opensearch-service/latest/developerguide/slr-aos.html) создана один раз в аккаунте. Для реальных приложений потребуются отдельные права сервисных аккаунтов и миграции. Конфигурация отдаёт [адреса сервисов](../infra/terraform/outputs.tf). Паролей в этих выходных значениях нет.

| Сервис | Как подключаться и что настроить в приложениях |
|---|---|
| [Aurora PostgreSQL](../infra/terraform/postgres.tf) | SQL/TLS на 5432 с IAM-аутентификацией. К writer идут записи и чтения, которым нужна последняя версия. К reader идут остальные чтения. В prod [ограничение RPO](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-disaster-recovery.html) в 60 с может приостановить коммиты при отставании резервного региона. |
| [ElastiCache Redis](../infra/terraform/redis.tf) | RESP/TLS на 6379 и IAM. В dev используется адрес единственного узла. В prod нужен клиент Redis Cluster с поддержкой перенаправлений. |
| [OpenSearch](../infra/terraform/search.tf) | Подписанные SigV4 запросы по HTTPS. При создании индекса задать две реплики в prod и ноль в dev. |
| [ClickHouse Cloud](../infra/terraform/search.tf) | HTTPS или SQL/TLS на адрес сервиса из ClickHouse Cloud. Разрешены только исходящие адреса NAT. Для аналитики нужен отдельный пользователь. |
| [Amazon MSK](../infra/terraform/kafka.tf) | SASL/IAM с TLS на 9098. Создать топики для трёх [типов событий](../api/events) до запуска приложений, используя параметры кластера из tfvars. Автосоздание отключено. |
| [S3 Standard](../infra/terraform/storage.tf) | HTTPS, закрытые бакеты с версионированием. Источники загружаются по подписанным ссылкам. Выдачу через CDN разрешить только для опубликованных объектов. В prod S3 асинхронно копирует версии во второй местный бакет и в Ирландию. Публикация требует подтверждения обеих копий. |

Для нулевой потери событий при отказе региона `event-ingest` должен писать одну пачку с теми же идентификаторами в оба кластера MSK и отвечать после двух подтверждений [acks=all](https://docs.aws.amazon.com/msk/latest/developerguide/msk-configuration-properties.html). При недоступности одного из них клиент сохраняет пачку для повтора. За семь суток хранения журнала обработчик должен выгрузить события в S3, сверить идентификаторы и обе реплики. События хранятся там минимум 13 месяцев, снятое аудио ещё три года с момента снятия. Удаление по дате загрузки не настроено, поскольку эта дата может быть раньше снятия на годы. Логику двойной записи, архивирования и сверки ещё предстоит реализовать в приложениях.

## Удалённое состояние

В [infra/terraform/envs](../infra/terraform/envs) и [infra/platform/envs](../infra/platform/envs) для dev и prod заданы четыре разных ключа S3. Для каждого включены шифрование и [блокировка через файл .tflock](https://developer.hashicorp.com/terraform/language/backend/s3). Перед реальным развёртыванием нужно заранее создать закрытый бакет с версионированием и заменить пример имени во всех четырёх файлах. Исполнителю нужны ListBucket для своего префикса, GetObject и PutObject для своего состояния и блокировки, DeleteObject только для блокировки.

Для облачного запуска нужны временные полномочия AWS, ключ [ClickHouse Cloud](https://registry.terraform.io/providers/ClickHouse/clickhouse/3.14.0/docs) и значения `TF_VAR_postgres_password`, `TF_VAR_clickhouse_password` из хранилища секретов. Пароли передаются через временные переменные в поля только для записи. При ротации нужно увеличить соответствующий счётчик `_wo_version`.

Для dev из корня проекта инициализация состояния выполняется отдельно для каждого каталога. Команда для контекста и настройка платформы понадобятся после создания EKS с машины, у которой есть доступ к его VPC. Для prod во всех аргументах нужно заменить `dev` на `prod`. При смене окружения проверяйте, что файл backend и `-var-file` относятся к одному окружению.

```powershell
terraform -chdir=infra/terraform init -reconfigure "-backend-config=envs/dev.backend.hcl"
aws eks update-kubeconfig --region eu-central-1 --name mts-spotify-dev --alias mts-spotify-dev
terraform -chdir=infra/platform init -reconfigure "-backend-config=envs/dev.backend.hcl"
```
