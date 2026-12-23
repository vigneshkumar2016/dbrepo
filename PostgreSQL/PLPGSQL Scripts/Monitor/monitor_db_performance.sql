\x on
\pset pager 0
WITH write_stats AS (
    SELECT
        SUM(heap_blks_hit + heap_blks_read)                     AS total_block_reads,
        SUM(heap_blks_hit)                                      AS buffer_hits,
        SUM(heap_blks_read)                                     AS disk_reads,
        ROUND(
            SUM(heap_blks_hit)::numeric /
            NULLIF(SUM(heap_blks_hit + heap_blks_read), 0) * 100, 2
        )                                                       AS buffer_hit_ratio
    FROM pg_statio_user_tables
),
bgwriter_stats AS (
    SELECT
        buffers_checkpoint                                      AS checkpoint_writes,
        buffers_clean                                           AS bgwriter_writes,
        buffers_backend                                         AS backend_writes,
        buffers_backend_fsync                                   AS backend_fsync,
        buffers_alloc                                           AS buffers_allocated,
        checkpoint_write_time                                   AS checkpoint_write_ms,
        checkpoint_sync_time                                    AS checkpoint_sync_ms,
        ROUND(
            buffers_backend::numeric /
            NULLIF(buffers_checkpoint + buffers_clean + buffers_backend, 0) * 100, 2
        )                                                       AS backend_write_ratio,
        checkpoints_timed,
        checkpoints_req,
        ROUND(
            checkpoints_req::numeric /
            NULLIF(checkpoints_timed + checkpoints_req, 0) * 100, 2
        )                                                       AS forced_checkpoint_ratio
    FROM pg_stat_bgwriter
),
index_write_stats AS (
    SELECT
        SUM(idx_blks_hit)                                       AS index_buffer_hits,
        SUM(idx_blks_read)                                      AS index_disk_reads,
        ROUND(
            SUM(idx_blks_hit)::numeric /
            NULLIF(SUM(idx_blks_hit + idx_blks_read), 0) * 100, 2
        )                                                       AS index_hit_ratio
    FROM pg_statio_user_indexes
),
db_write_stats AS (
    SELECT
        tup_inserted                                            AS total_inserts,
        tup_updated                                             AS total_updates,
        tup_deleted                                             AS total_deletes,
        tup_inserted + tup_updated + tup_deleted                AS total_writes,
        blks_read                                               AS disk_block_reads,
        blks_hit                                                AS buffer_block_hits,
        ROUND(
            blks_hit::numeric /
            NULLIF(blks_hit + blks_read, 0) * 100, 2
        )                                                       AS overall_cache_hit_ratio,
        deadlocks,
        conflicts,
        temp_files,
        pg_size_pretty(temp_bytes)                              AS temp_data_written
    FROM pg_stat_database
    WHERE datname = current_database()
)
SELECT
    -- =============================================
    -- OVERALL DB WRITE STATS
    -- =============================================
    d.total_inserts,
    d.total_updates,
    d.total_deletes,
    d.total_writes,
    d.overall_cache_hit_ratio,
    CASE
        WHEN d.overall_cache_hit_ratio < 90
            THEN 'Low Cache Hit — High Disk I/O'
        WHEN d.overall_cache_hit_ratio < 95
            THEN 'Moderate Cache Hit — Monitor Disk I/O'
        ELSE
            'Good Cache Hit Ratio'
    END                                                         AS cache_hit_status,

    -- =============================================
    -- BGWRITER — KEY SLOW WRITE INDICATORS
    -- =============================================
    b.checkpoint_writes,
    b.bgwriter_writes,
    b.backend_writes,
    b.backend_fsync,
    b.backend_write_ratio,
    CASE
        WHEN b.backend_write_ratio > 20
            THEN 'High Backend Writes — shared_buffers too small'
        WHEN b.backend_write_ratio > 10
            THEN 'Moderate Backend Writes — Consider tuning shared_buffers'
        ELSE
            'Backend Writes Normal'
    END                                                         AS backend_write_status,

    -- ✅ fix: cast double precision to numeric before ROUND
    CONCAT(
        ROUND(b.checkpoint_write_ms::numeric / 1000, 2), 's'
    )                                                           AS checkpoint_write_time,
    CONCAT(
        ROUND(b.checkpoint_sync_ms::numeric / 1000, 2), 's'
    )                                                           AS checkpoint_sync_time,

    b.checkpoints_timed,
    b.checkpoints_req                                           AS forced_checkpoints,
    b.forced_checkpoint_ratio,
    CASE
        WHEN b.forced_checkpoint_ratio > 20
            THEN 'Too Many Forced Checkpoints — Increase max_wal_size'
        WHEN b.forced_checkpoint_ratio > 10
            THEN 'Some Forced Checkpoints — Monitor max_wal_size'
        ELSE
            'Checkpoints Normal'
    END                                                         AS checkpoint_status,

    -- =============================================
    -- BUFFER & INDEX HIT RATIO
    -- =============================================
    w.buffer_hits,
    w.disk_reads,
    w.buffer_hit_ratio                                          AS table_buffer_hit_ratio,
    i.index_hit_ratio,
    CASE
        WHEN i.index_hit_ratio < 90
            THEN 'Low Index Hit Ratio — Index reads hitting disk'
        ELSE
            'Index Hit Ratio Normal'
    END                                                         AS index_hit_status,

    -- =============================================
    -- TEMP FILES — MEMORY PRESSURE
    -- =============================================
    d.temp_files,
    d.temp_data_written,
    CASE
        WHEN d.temp_files > 100
            THEN 'High Temp Files — Increase work_mem'
        WHEN d.temp_files > 10
            THEN 'Some Temp Files — Monitor work_mem'
        ELSE
            'Temp Files Normal'
    END                                                         AS temp_file_status,

    -- =============================================
    -- DEADLOCKS & CONFLICTS
    -- =============================================
    d.deadlocks,
    d.conflicts,
    CASE
        WHEN d.deadlocks > 10
            THEN 'High Deadlocks — Review write transaction order'
        WHEN d.deadlocks > 0
            THEN 'Some Deadlocks — Monitor write patterns'
        ELSE
            'No Deadlocks'
    END                                                         AS deadlock_status,

    -- =============================================
    -- OVERALL WRITE HEALTH
    -- =============================================
    CASE
        WHEN b.backend_write_ratio > 20
            OR d.overall_cache_hit_ratio < 90
            OR b.forced_checkpoint_ratio > 20
            OR d.temp_files > 100
            THEN 'Writes are SLOW — Immediate tuning required'
        WHEN b.backend_write_ratio > 10
            OR d.overall_cache_hit_ratio < 95
            OR b.forced_checkpoint_ratio > 10
            OR d.temp_files > 10
            THEN 'Writes are MODERATE — Monitor and tune'
        ELSE
            'Writes are HEALTHY'
    END                                                         AS overall_write_health

FROM
    write_stats         w,
    bgwriter_stats      b,
    index_write_stats   i,
    db_write_stats      d;
