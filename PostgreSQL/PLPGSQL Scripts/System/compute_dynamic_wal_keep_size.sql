WITH db_sizes AS (
    SELECT SUM(pg_database_size(datname)) AS total_db_size
    FROM pg_database
),
wal_stats AS (
    SELECT 
        COUNT(*) AS wal_count, 
        EXTRACT(EPOCH FROM (MAX(wal_creation) - MIN(wal_creation))) / 60 AS total_wal_minutes,
        SUM((pg_stat_file('pg_wal/' || wal_file)).size) AS total_wal_size  -- Sum WAL file sizes
    FROM (
        SELECT name AS wal_file 
        FROM pg_ls_waldir() 
        WHERE name ~ '^[0-9A-F]{24}$'  -- Only keep valid WAL files (ignores .history files)
    ) AS wals
    CROSS JOIN LATERAL (
        SELECT (pg_stat_file('pg_wal/' || wal_file)).modification AS wal_creation
    ) AS wal_info
),
wal_config AS (
    SELECT setting::bigint * 1024 * 1024 AS wal_keep_size  -- Convert MB to bytes
    FROM pg_settings 
    WHERE name = 'wal_keep_size'
),
shared_buffers_config AS (
    SELECT setting::bigint * (SELECT current_setting('block_size')::bigint) AS shared_buffers
    FROM pg_settings
    WHERE name = 'shared_buffers'
),
wal_overall AS (
    SELECT COUNT(*) AS total_wal_file_count FROM pg_ls_waldir()
)
SELECT 
    :'HOST' as vip,
    pg_size_pretty(db_sizes.total_db_size) AS overall_db_size,  -- Overall database size
    pg_size_pretty(
        ROUND(
            (db_sizes.total_db_size * (15.0 / 100)) * (wal_stats.wal_count / NULLIF(wal_stats.total_wal_minutes, 0))
        )::bigint
    ) AS dynamically_generated_wal_keep_size,
    ROUND(wal_stats.wal_count / NULLIF(wal_stats.total_wal_minutes, 0), 0) AS wals_per_minute,
    pg_size_pretty(
        ROUND(wal_stats.total_wal_size / NULLIF(wal_stats.total_wal_minutes, 0))::bigint
    ) AS wal_size_per_minute,
    pg_size_pretty(wal_config.wal_keep_size) AS wal_keep_size,  -- Convert to human-readable format
    pg_size_pretty(shared_buffers_config.shared_buffers) AS shared_buffers,  -- Convert shared_buffers to human-readable
    wal_overall.total_wal_file_count AS overall_wal_file_count  -- Total number of WAL files
FROM db_sizes, wal_stats, wal_config, shared_buffers_config, wal_overall;
