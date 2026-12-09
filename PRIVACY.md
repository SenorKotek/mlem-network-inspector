# Privacy / Конфиденциальность

## English

Mlem Network Inspector stores settings in macOS preferences, measurements in a local SQLite database under Application Support and optional proxy credentials in Keychain. There is no telemetry, advertising, tracking SDK, registration or cloud sync. Automatic network checks occur only while an enabled monitoring profile is active. The app does not capture packets or inspect other apps' traffic.

| Trigger | Network recipient |
| --- | --- |
| Service tests | Exact HTTPS URLs in the active catalog, plus HTTPS redirect targets where enabled |
| Public IP lookup when enabled | `api.ipify.org`, `api6.ipify.org` |
| Geolocation when enabled | `get.geojs.io`, with the observed IP in the request path |
| Observed DNS resolver after confirmation | TXT for `whoami.ds.akahelp.net` via macOS DNS. The app retains the reported resolver and discards ECS data |
| Confirmed speed test | Cloudflare's documented `speed.cloudflare.com/__down` and `/__up`, including the h3 host and parallel t0–t3 hosts, or user-configured HTTPS or LibreSpeed URLs. Upload bodies contain random bytes |
| Confirmed speed test with an authorized ICMP target | Up to five echo requests to that configured IP when the system connection is used |

The network recipient may see source IP, request times and the data required to process the request. When you select a proxy, that proxy also receives the applicable connection metadata. DNS resolution can involve the configured OS resolver. HTTPS certificate verification is always enabled. Do not enter credentials or tokens into catalog URLs. The app stores user-configured addresses locally and can include them in a full export.

Settings can delete history or reset application data, including saved profile credentials and the app's login item. Reset cannot remove exports that have already been saved or provider-side records. Redacted reports keep measurements and timestamps and omit addresses, endpoints, routes and user-defined names. Review a full export before sharing it.

## Русский

Mlem Network Inspector хранит настройки в параметрах macOS, замеры в локальной базе SQLite в Application Support, а сохранённые учётные данные прокси — в Связке ключей. В приложении нет телеметрии, рекламы, трекеров, регистрации и облачной синхронизации. Автоматические сетевые запросы выполняются только для активного профиля с включённым мониторингом. Приложение не захватывает пакеты и не читает трафик других приложений.

| Действие | Получатель запроса |
| --- | --- |
| Проверка сервиса | Точные адреса HTTPS из каталога, а при разрешённых перенаправлениях — адреса переходов HTTPS |
| Определение внешнего IP, если включено | `api.ipify.org`, `api6.ipify.org` |
| Геолокация, если включена | `get.geojs.io`, с наблюдаемым IP в адресе запроса |
| Определение наблюдаемого DNS-резолвера после подтверждения | TXT для `whoami.ds.akahelp.net` через DNS macOS. Приложение сохраняет сообщённый адрес резолвера и отбрасывает сведения ECS |
| Подтверждённая проверка скорости | Документированные адреса Cloudflare `speed.cloudflare.com/__down` и `/__up` включая адрес h3 и параллельные точки t0–t3, либо заданные пользователем точки HTTPS или LibreSpeed. Для отдачи используются случайные байты |
| Подтверждённая проверка скорости с разрешённой целью ICMP | До пяти эхо-запросов к указанному IP при использовании системного соединения |

Получатель может видеть исходный IP, время запросов и данные, необходимые для обработки. При использовании прокси он также видит соответствующие сведения о соединении. При разрешении имён участвуют настроенные резолверы ОС. Проверка HTTPS-сертификатов всегда включена. Не указывайте пароли или токены в URL каталога. Заданные пользователем адреса хранятся локально и могут попасть в полный экспорт.

В настройках можно удалить историю или сбросить данные приложения, включая учётные данные профилей и объект входа. Сброс не удаляет уже выгруженные файлы и записи у поставщиков. Обезличенный отчёт сохраняет замеры и даты, исключая адреса, точки проверки, маршруты и пользовательские названия. Перед отправкой полного отчёта проверьте его содержимое.
