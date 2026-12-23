# object-store

S3-совместимое хранилище. Исходники закрыты, аудио выдаётся через CDN. Минимум три копии аудио в двух регионах, снятые версии хранятся три года.

| Ключ | Формат и метаданные |
|---|---|
| `source/<supplierId>/<releaseId>/<assetId>/<sha256>` | FLAC / WAV, JPEG / PNG, Content-Type, Content-Length, SHA-256 |
| `audio/<trackId>/<contentVersion>/<codec>/<bitrate>.bin` | Зашифрованный файл с диапазонами сегментов, Content-Length, ETag, SHA-256 |
| `revocations/<country>/current.json` | Подписанный снимок, ETag, короткий Cache-Control |
| `revocations/<country>/<version>.json` | Неизменяемый подписанный снимок, ETag |

| Связь | Операция | Запрос и ответ |
|---|---|---|
| 6, С1 | `readAudioObject` | `GET /<key>`: Range → 206 с Content-Range и телом, снимок → 200 с JSON. Ошибки 403, 404, 416. |
| 21, С5 | `putSourceObject` | Подписанный `PUT /<key>` с Content-Length, Content-Type и SHA-256 → 200 и ETag. Повтор тех же байтов безопасен. 400 при несовпадении содержимого, 403 при истечении подписи. |
| 22, С5 | `headSourceObject` | `HEAD /<key>` служебной ролью → 200 с длиной, типом, ETag и SHA-256 либо 404. |
| 25a, С5 | `readSourceObject` | `GET /<key>` служебной ролью → 200 с оригиналом и метаданными, 206 для диапазона. |
| 25b/25c, С1/С5 | `writeAudioObject` | `PUT /<key>` из media-worker → 200 с ETag и SHA-256. Аудиоверсия неизменяема. Текущий снимок обновляется по If-Match, иначе 412. |

При 412 сравниваются версии. Повторы после 503/504 и сетевых ошибок ограничены BUDGET.
