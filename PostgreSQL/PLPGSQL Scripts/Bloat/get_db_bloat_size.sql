WITH bloat_estimate AS (
    SELECT
        schemaname,
        relname,
        pg_total_relation_size(quote_ident(schemaname) || '.' || quote_ident(relname)) AS total_bytes,
        pg_relation_size(quote_ident(schemaname) || '.' || quote_ident(relname))       AS table_bytes,
        n_live_tup,
        n_dead_tup,
        -- Estimate actual used space
        CEIL(n_live_tup * (
            SELECT SUM(avg_width) + 28  -- 28 bytes tuple header overhead
            FROM pg_stats s
            WHERE s.schemaname = t.schemaname
              AND s.tablename = t.relname
        )) AS estimated_live_bytes
    FROM pg_stat_user_tables t
)
SELECT
    schemaname,
    relname                                                       AS tablename,
    pg_size_pretty(total_bytes)                                   AS total_size,
    pg_size_pretty(estimated_live_bytes::bigint)                  AS estimated_live_size,
    pg_size_pretty(table_bytes - COALESCE(estimated_live_bytes, 0)::bigint)
                                                                  AS estimated_bloat,
    ROUND(
        (100.0 * (table_bytes - COALESCE(estimated_live_bytes, 0)) /
        NULLIF(table_bytes, 0))::numeric, 2
    )                                                             AS bloat_pct,
    n_live_tup,
    n_dead_tup
FROM bloat_estimate
WHERE table_bytes > 0
ORDER BY total_bytes DESC;
