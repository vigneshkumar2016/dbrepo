WITH
-- check if table attributes are using any of vector extension properties as in attribute type
-- attribute type such as 'vector', 'halfvec', 'bitvec', 'sparsevec'
vector_usage AS (
    SELECT COUNT(*) AS vec_count
    FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_type t ON t.oid = a.atttypid
    WHERE t.typname IN ('vector', 'halfvec', 'bitvec', 'sparsevec')
      AND a.attnum > 0
      AND n.nspname NOT IN ('information_schema','pg_catalog', 'pg_toast')
),

-- check if table attributes are using any of age extension properties as in attribute type
-- attribute type such as 'graphid', 'label', 'edge'
age_usage AS (
    SELECT COUNT(*) AS age_count
    FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_type t ON t.oid = a.atttypid
    WHERE t.typname IN ('graphid', 'label', 'edge')
      AND a.attnum > 0
      AND n.nspname NOT IN ('information_schema','pg_catalog', 'pg_toast')
),
vector_ext AS (
    SELECT COUNT(*) AS is_installed
    FROM pg_extension
    WHERE extname IN ('vector', 'vchord_bm25', 'pg_tokenizer')
),
age_ext AS (
    SELECT COUNT(*) AS is_installed
    FROM pg_extension
    WHERE extname IN ('age')
),

ext_list AS (
        SELECT
    COALESCE(
        array_agg(extname ORDER BY extname),
        ARRAY['none']
                ) AS db_extensions
        FROM pg_extension
),

-- returns the duration of how long the db been active on transaction
db_last_used AS (
        SELECT age(now(), MIN(backend_start)) AS db_active_duration
                FROM pg_stat_activity
        WHERE datname = current_database()
)
SELECT
    current_setting('server_version_num')::int / 10000 AS pg_version,
    current_database() AS db,
        pg_size_pretty(pg_database_size(current_database())) as dbsize,
        db_active_duration,
    (vector_ext.is_installed > 0 AND vector_usage.vec_count > 0) AS is_vector_used,
    (age_ext.is_installed > 0 AND age_usage.age_count > 0) AS is_apache_age_used,
        db_extensions
FROM db_last_used, vector_usage, age_usage, vector_ext, age_ext, ext_list

-- exclude returning results on system databases or restricted databases
WHERE current_database() NOT IN (
        'template1', 'template0'
        );