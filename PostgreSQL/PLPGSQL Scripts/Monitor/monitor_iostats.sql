\pset pager 0
\x on
WITH io_stats AS (
    SELECT
        SUM(heap_blks_read)                                     AS table_disk_blocks_read,
        SUM(heap_blks_hit)                                      AS table_buffer_hits,
        -- convert blocks to MB (each block = 8KB by default)
        ROUND(
            SUM(heap_blks_read)::numeric * 8 / 1024, 2
        )                                                       AS table_disk_read_mb,
        ROUND(
            SUM(heap_blks_hit)::numeric * 8 / 1024, 2
        )                                                       AS table_buffer_read_mb
    FROM pg_statio_user_tables
),
index_io_stats AS (
    SELECT
        SUM(idx_blks_read)                                      AS index_disk_blocks_read,
        SUM(idx_blks_hit)                                       AS index_buffer_hits,
        ROUND(
            SUM(idx_blks_read)::numeric * 8 / 1024, 2
        )                                                       AS index_disk_read_mb,
        ROUND(
            SUM(idx_blks_hit)::numeric * 8 / 1024, 2
        )                                                       AS index_buffer_read_mb
    FROM pg_statio_user_indexes
),
bgwriter_io AS (
    SELECT
        buffers_checkpoint                                      AS checkpoint_buffers,
        buffers_clean                                           AS bgwriter_buffers,
        buffers_backend                                         AS backend_buffers,
        buffers_backend_fsync                                   AS backend_fsync_count,

        -- convert buffers to MB (each buffer = 8KB)
        ROUND(
            buffers_checkpoint::numeric * 8 / 1024, 2
        )                                                       AS checkpoint_write_mb,
        ROUND(
            buffers_clean::numeric * 8 / 1024, 2
        )                                                       AS bgwriter_write_mb,
        ROUND(
            buffers_backend::numeric * 8 / 1024, 2
        )                                                       AS backend_write_mb,
        ROUND(
            (buffers_checkpoint + buffers_clean + buffers_backend)::numeric
            * 8 / 1024, 2
        )                                                       AS total_write_mb,

        -- checkpoint timing
        ROUND(checkpoint_write_time::numeric / 1000, 2)        AS checkpoint_write_secs,
        ROUND(checkpoint_sync_time::numeric  / 1000, 2)        AS checkpoint_sync_secs,

        -- MB/s during checkpoint
        ROUND(
            CASE
                WHEN checkpoint_write_time > 0
                THEN (buffers_checkpoint::numeric * 8 / 1024)
                     / (checkpoint_write_time::numeric / 1000)
                ELSE 0
            END, 2
        )                                                       AS checkpoint_write_mbps,

        checkpoints_timed,
        checkpoints_req,
        ROUND(
            checkpoints_req::numeric /
            NULLIF(checkpoints_timed + checkpoints_req, 0) * 100, 2
        )                                                       AS forced_checkpoint_ratio
    FROM pg_stat_bgwriter
),
db_io AS (
    SELECT
        blks_read                                               AS disk_blocks_read,
        blks_hit                                                AS buffer_hits,
        ROUND(blks_read::numeric * 8 / 1024, 2)                AS disk_read_mb,
        ROUND(blks_hit::numeric  * 8 / 1024, 2)                AS buffer_hit_mb,
        ROUND(
            blks_hit::numeric /
            NULLIF(blks_hit + blks_read, 0) * 100, 2
        )                                                       AS cache_hit_ratio,
        tup_inserted                                            AS total_inserts,
        tup_updated                                             AS total_updates,
        tup_deleted                                             AS total_deletes,
        tup_inserted + tup_updated + tup_deleted                AS total_writes,
        deadlocks,
        temp_files,
        ROUND(temp_bytes::numeric / (1024 * 1024), 2)          AS temp_write_mb
    FROM pg_stat_database
    WHERE datname = current_database()
)
SELECT
    -- =============================================
    -- DISK READ I/O
    -- =============================================
    io.table_disk_read_mb                                       AS table_disk_read_mb,
    io.table_buffer_read_mb                                     AS table_buffer_read_mb,
    idx.index_disk_read_mb                                      AS index_disk_read_mb,
    idx.index_buffer_read_mb                                    AS index_buffer_read_mb,
    ROUND(
        io.table_disk_read_mb + idx.index_disk_read_mb, 2
    )                                                           AS total_disk_read_mb,
    ROUND(
        io.table_buffer_read_mb + idx.index_buffer_read_mb, 2
    )                                                           AS total_buffer_read_mb,

    -- =============================================
    -- DISK WRITE I/O (MB)
    -- =============================================
    b.checkpoint_write_mb                                       AS checkpoint_write_mb,
    b.bgwriter_write_mb                                         AS bgwriter_write_mb,
    b.backend_write_mb                                          AS backend_write_mb,
    b.total_write_mb                                            AS total_write_mb,

    -- =============================================
    -- WRITE THROUGHPUT (MB/s)
    -- =============================================
    b.checkpoint_write_mbps                                     AS checkpoint_write_mbps,
    CASE
        WHEN b.checkpoint_write_mbps < 10
            THEN 'Slow Checkpoint Writes — Disk I/O bottleneck'
        WHEN b.checkpoint_write_mbps < 50
            THEN 'Moderate Checkpoint Writes'
        ELSE
            'Fast Checkpoint Writes'
    END                                                         AS checkpoint_write_status,

    -- =============================================
    -- CHECKPOINT TIMING
    -- =============================================
    b.checkpoint_write_secs                                     AS checkpoint_write_secs,
    b.checkpoint_sync_secs                                      AS checkpoint_sync_secs,
    b.checkpoints_timed                                         AS scheduled_checkpoints,
    b.checkpoints_req                                           AS forced_checkpoints,
    b.forced_checkpoint_ratio                                   AS forced_checkpoint_pct,
    CASE
        WHEN b.forced_checkpoint_ratio > 20
            THEN 'Too Many Forced Checkpoints — Increase max_wal_size'
        WHEN b.forced_checkpoint_ratio > 10
            THEN 'Some Forced Checkpoints — Monitor max_wal_size'
        ELSE
            'Checkpoints Normal'
    END                                                         AS checkpoint_status,

    -- =============================================
    -- CACHE HIT RATIO
    -- =============================================
    d.cache_hit_ratio,
    CASE
        WHEN d.cache_hit_ratio < 90
            THEN 'Low Cache Hit — Too many disk reads'
        WHEN d.cache_hit_ratio < 95
            THEN 'Moderate Cache Hit — Monitor disk reads'
        ELSE
            'Good Cache Hit Ratio'
    END                                                         AS cache_hit_status,

    -- =============================================
    -- TEMP WRITE I/O
    -- =============================================
    d.temp_files                                                AS temp_files,
    d.temp_write_mb                                             AS temp_write_mb,
    CASE
        WHEN d.temp_write_mb > 1024
            THEN 'High Temp Writes — Increase work_mem'
        WHEN d.temp_write_mb > 100
            THEN 'Moderate Temp Writes — Monitor work_mem'
        ELSE
            'Temp Writes Normal'
    END                                                         AS temp_write_status,

    -- =============================================
    -- WRITE OPERATIONS
    -- =============================================
    d.total_inserts,
    d.total_updates,
    d.total_deletes,
    d.total_writes,
    d.deadlocks,

    -- =============================================
    -- OVERALL I/O HEALTH
    -- =============================================
    CASE
        WHEN d.cache_hit_ratio < 90
            OR b.forced_checkpoint_ratio > 20
            OR b.checkpoint_write_mbps < 10
            OR d.temp_write_mb > 1024
            THEN 'I/O is SLOW — Immediate tuning required'
        WHEN d.cache_hit_ratio < 95
            OR b.forced_checkpoint_ratio > 10
            OR b.checkpoint_write_mbps < 50
            OR d.temp_write_mb > 100
            THEN 'I/O is MODERATE — Monitor and tune'
        ELSE
            'I/O is HEALTHY'
    END                                                         AS overall_io_health

FROM
    io_stats            io,
    index_io_stats      idx,
    bgwriter_io         b,
    db_io               d;
