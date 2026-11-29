# gp-data-map: Greenplum Table Analysis & Synthetic Data Framework

**Платформа:** Greenplum 6 / PostgreSQL 9.4.26

Набор SQL-функций для анализа таблиц Greenplum и генерации синтетических данных,
максимально близких к production-распределению.

## Структура

| Файл | Назначение |
|------|-----------|
| `01_core_statistics.sql` | Базовые функции: nulls, distinct, min/max/avg, медиана (PG 9.4 compatible) |
| `02_format_detection.sql` | Автоопределение форматов (email, UUID, IP, дата, phone и 30+ паттернов) |
| `03_analysis.sql` | Основной анализ таблицы — `gpdm_analyze_table()` |
| `04_generation.sql` | Генерация синтетических данных с шумом |
| `05_summary.sql` | Обзор схемы и кардинальности |
| `06_examples.sql` | Практические примеры запросов |
| `README.md` | Этот файл |

## Быстрый старт

```sql
-- 1. Применить все функции (по порядку)
\i 01_core_statistics.sql
\i 02_format_detection.sql
\i 03_analysis.sql
\i 04_generation.sql
\i 05_summary.sql

-- 2. Проанализировать таблицу
SELECT * FROM gpdm_analyze_table('public', 'users');

-- 3. Обзор всех таблиц схемы
SELECT * FROM gpdm_schema_overview('public');

-- 4. Кардинальность всех колонок
SELECT * FROM gpdm_cardinality_overview('public', 'users');

-- 5. Сгенерировать синтетику (1000 строк)
SELECT gpdm_generate_synthetic('public', 'users', 'public', 'users_fake', 1000);
```

## Основные функции

### gpdm_analyze_table(schema, table)

Возвращает одну строку на каждую колонку таблицы:

| Колонка результата | Описание |
|---------------------|----------|
| `col_name`, `col_type`, `col_full_type` | Имя, тип, полное определение типа |
| `total_rows`, `null_count`, `null_pct` | Общее число строк, пропуски, % пропусков |
| `distinct_count`, `cardinality_ratio` | Уникальных значений, % от non-null |
| `text_min_len` ... `text_max_val` | Для текстов: длины (min/max/avg/median) и значения |
| `num_min` ... `num_stddev` | Для чисел: min/max/avg/median/stddev |
| `date_min` ... `date_median` | Для дат: диапазон и медиана |
| `bool_true_count` ... `bool_false_pct` | Для boolean: распределение |
| `primary_format`, `format_ratio` | Обнаруженный формат и % совпадений |
| `top_value`, `top_value_count`, `top_value_pct` | Наиболее частое значение |

### gpdm_detect_formats(schema, table, column)

Определяет форматы данных в текстовой колонке. Поддерживает 30+ паттернов:
`email`, `uuid_v4`, `ipv4`, `ipv6`, `phone_intl`, `phone_paren`, `ssn`,
`zip_us`, `iso_date`, `iso_datetime`, `unix_ts`, `currency`, `percentage`,
`url_http`, `hex`, `mac_addr`, `semver`, `base64`, `json_like` и др.

Возвращает: `format_name`, `pattern`, `match_count`, `match_ratio`.

### gpdm_generate_synthetic(schema, source, target_schema, target_table, rows)

Создаёт новую таблицу с синтетическими данными:

| Тип колонки | Метод генерации |
|-------------|----------------|
| Низкая кардинальность (< 100) | Сэмплирование из пула + noise 5% |
| Высокая кардинальность | Сэмплирование + noise 2% |
| Числа | Сэмплирование + `gpdm_noise_numeric` (±5%) |
| Строки | Сэмплирование + `gpdm_noise_string` (перемешивание) |
| Даты | Сэмплирование + `gpdm_noise_date` (сдвиг) |
| Boolean | Случайное распределение ~50/50 |
| UUID | `gen_random_uuid()` |

## Уровни шума

| Уровень | Значение | Эффект |
|---------|----------|--------|
| Минимальный | 0.01 | Почти копии, ±1% |
| Низкий | 0.05 | Лёгкие вариации, ±5% |
| Средний | 0.10 | Заметные отличия, ±10% |
| Высокий | 0.25 | Сильные отличия, ±25% |

## PG 9.4 совместимость

Фреймворк полностью совместим с PostgreSQL 9.4.26:
- Медиана реализуется через `ORDER BY ... LIMIT 1 OFFSET` вместо `percentile_cont WITHIN GROUP` (появился в PG 9.5)
- Типы определяются через `'typename'::regtype` вместо несуществующих `typeoid()`
- `attidentity` заменён на `false` (identity columns появились в PG 10)

## Сравнение продакшн vs синтетика

```sql
-- Сравниваем распределения
SELECT
    'production' AS source, col_name, null_count, distinct_count
FROM gpdm_analyze_table('public', 'orders')
UNION ALL
SELECT
    'synthetic' AS source, col_name, null_count, distinct_count
FROM gpdm_analyze_table('public', 'orders_fake')
ORDER BY col_name, source;
```
