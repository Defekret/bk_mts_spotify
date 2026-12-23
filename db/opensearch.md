# opensearch

| Индекс, ключ | Поля и типы |
|---|---|
| `catalog-v1`, `<kind>:<id>` | `id,kind,countries,artistIds,albumId,status` keyword, `title` text и `title.exact` keyword, `suggest` search_as_you_type, `releaseAt` date, `version` long, `popularity` rank_feature |
| `public-playlists-v1`, `publicId` | `publicId` keyword, `title` text, `suggest` search_as_you_type, `version` long, `visible` boolean. Только публичные поля. |
| `public-track-counts-v1`, `trackId` | `plays` long, `snapshotDay` date |

## queryCatalog (9, С2)

Один `POST /_msearch` с фильтрами страны и видимости, курсором `search_after` и устойчивой сортировкой по `id` или `publicId`.

- `suggest`: `multi_match` по `suggest` и n-граммам с `bool_prefix`, запасной `match` с `fuzziness=AUTO`. Каталог и публичные плейлисты, до 10 результатов.
- `search`: название и транслитерация, `fuzziness=AUTO`. Треки и альбомы проходят `status=available`, `releaseAt<=now`, плейлисты — `visible=true`.
- `getCatalogPage`: вид и ID, дочерние документы по `albumId` или `artistIds`. Анонс `announced` возвращает метаданные без доступного аудио. Страница трека запрашивает счётчик командой `ids` в том же вызове и добавляет `plays` / `playsAsOf`, если срез есть.

## upsertCatalog (27, С3/С4/С5)

`POST /_bulk` с действием `index`, `_id`, `version` и `version_type=external_gte`. Та же версия повторяется с тем же телом, 409 для старой версии пропускается. Ошибки полей и mapping передаются на разбор.

- Снятие релиза: новая версия со `status=hidden`.
- Скрытие плейлиста: новая версия с `publicId` и `visible=false`, без заголовка.
- Счётчики: до 1000 обновлений на пакет. Монотонная версия — номер дня Unix.
