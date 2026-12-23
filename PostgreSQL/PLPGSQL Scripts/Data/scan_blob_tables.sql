SELECT
    current_database() as db,
    n.nspname                                                       AS schema_name,
    c.relname                                                       AS table_name,
    a.attname                                                       AS column_name,
    t.typname                                                       AS data_type,
    c.reltuples::BIGINT                                             AS estimated_row_count,
    pg_size_pretty(pg_relation_size(c.oid))                        AS table_size,
    pg_size_pretty(pg_indexes_size(c.oid))                         AS index_size,
    pg_size_pretty(COALESCE(pg_total_relation_size(c.reltoastrelid), 0)) AS toast_size,
    pg_size_pretty(pg_total_relation_size(c.oid))                  AS total_size,
    pg_total_relation_size(c.oid)                                   AS total_bytes  -- raw bytes for sorting
FROM 
    pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class c      ON a.attrelid = c.oid
    JOIN pg_catalog.pg_namespace n  ON c.relnamespace = n.oid
    JOIN pg_catalog.pg_type t       ON a.atttypid = t.oid
WHERE 
    t.typname IN ('bytea', 'oid')
    AND c.relkind = 'r'
    AND a.attnum > 0
    AND NOT a.attisdropped
    AND n.nspname NOT IN ('pg_catalog', 'information_schema')  -- Exclude system schemas
ORDER BY 
    total_bytes DESC;
