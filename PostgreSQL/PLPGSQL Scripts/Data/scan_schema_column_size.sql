-- scan schema column size on each table

SELECT
        current_database() as db,
    ps.schemaname AS schema_name,
    ps.tablename AS table_name,
    ps.attname AS column_name,
    pg_size_pretty(ps.avg_width::bigint) AS avg_column_size,
    c.reltuples::bigint AS row_count,
    pg_size_pretty((ps.avg_width * c.reltuples)::bigint) AS est_column_size,
    pg_size_pretty(pg_total_relation_size(format('%I.%I', ps.schemaname, ps.tablename)::regclass)::bigint)
        AS table_size
FROM pg_stats ps
JOIN pg_class c
    ON c.relname = ps.tablename
JOIN pg_namespace n
    ON n.oid = c.relnamespace
   AND n.nspname = ps.schemaname
   AND n.nspname not in ('pg_catalog', 'repmgr', 'pg_toast', 'information_schema')
ORDER BY table_size, est_column_size DESC NULLS LAST;
