# redis

Сессии хранятся в регионе аккаунта. Хеш-тег `{accountId}` объединяет ключи аккаунта на одном шарде.

## playbackSession (3, С1)

| Ключ | Тип и поля | TTL |
|---|---|---|
| `lease:{accountId}` | Hash: deviceId, playbackId, generation | Продлевается при renew |
| `skip:{accountId}` | ZSET: playbackId → время в мс | 1 ч |
| `play:{accountId}:<playbackId>:<action>` | Hash: requestHash, generation, remainingSkips, result | Окно повторов |
| `proof:{accountId}:<deviceId>:<trackId>` | Hash: подписанное подтверждение, версия прав, срок | До 24 ч |
| `downloads:{accountId}` | ZSET: deviceId → дата окончания лицензии | До последней даты |
| `download:{accountId}:<deviceId>` | Set: trackId | До окончания лицензии |

`EVALSHA playbackSession <n> <keys...> <accountId> <deviceId> <playbackId> <requestHash> <action> <mode> <trackId> <plan> <nowMs> <ttlMs>` атомарно проверяет результат повтора, меняет аренду при переносе и продлевает её при совпадении устройства и поколения. Для Free `ZREMRANGEBYSCORE → ZCARD → ZADD NX` ограничивает пропуски шестью за скользящий час. Для офлайна проверяются Premium, 5 устройств и 10 000 треков на устройство. Подтверждение связано с аккаунтом, устройством, треком и страной.

Результат: `allowed`, `generation`, `remainingSkips`, `offlineLeaseUntil`. Ошибки: `conflict` при смене хэша, `skip_limit`, `device_limit`, `track_limit`, `lost_lease`. При `NOSCRIPT` загружается поставляемый скрипт.

## getDiscoveryCache / putDiscoveryCache (8, С2)

Ключ `discover:<operation>:<country>:<hash>`. Хэш включает нормализованный запрос, тип, ID, курсор и размер страницы. Значение — публичный JSON.

- `GET <key>`: nil при промахе.
- `SET <key> <json> EX <ttlSeconds>`: TTL ограничен ближайшим изменением видимости. Отставание индекса и TTL в сумме укладываются в 15 минут.
