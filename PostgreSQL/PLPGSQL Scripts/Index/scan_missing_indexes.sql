-- analyze missing indexes

WITH seq_scans AS (
    SELECT
        relid,
        schemaname,
        relname,
        seq_scan,
        seq_tup_read,
        idx_scan
    FROM pg_stat_user_tables
    WHERE seq_scan > 0
      AND idx_scan = 0
),
stat_cols AS (
    SELECT
        (quote_ident(schemaname) || '.' || quote_ident(tablename))::regclass AS relid,
        schemaname,
        tablename AS relname,
        attname,
        null_frac,
        correlation,
        n_distinct
    FROM pg_stats
    WHERE attname IS NOT NULL
),
candidate_cols AS (
    SELECT
        sc.schemaname,
        sc.relname,
        sc.relid,
        sc.seq_scan,
        sc.seq_tup_read,
        st.attname,
        st.null_frac,
        st.correlation,
        st.n_distinct
    FROM seq_scans sc
    JOIN stat_cols st
      ON st.relid = sc.relid
),
ranked AS (
    SELECT
        *,
        row_number() OVER (
            PARTITION BY schemaname, relname
            ORDER BY abs(correlation) DESC NULLS LAST,
                     n_distinct DESC NULLS LAST
        ) AS rn
    FROM candidate_cols
)
SELECT
    schemaname,
    relname AS table_name,
    attname AS suggested_column,
    seq_scan,
    seq_tup_read,
    ROUND(n_distinct::numeric, 2) AS distinct_ratio,
    'CREATE INDEX ON ' || quote_ident(schemaname) || '.' ||
        quote_ident(relname) || '(' || quote_ident(attname) || ');'
        AS suggested_index
FROM ranked
WHERE rn = 1
ORDER BY schemaname, table_name;

