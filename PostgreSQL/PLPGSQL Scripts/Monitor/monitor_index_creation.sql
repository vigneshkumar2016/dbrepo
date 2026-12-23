SELECT 
    pid,
    datname,
    pg_size_pretty(pg_database_size(datname)) as dbsize,
    command,
    phase,
    blocks_done,
    blocks_total,
    (blocks_total - blocks_done) AS blocks_remaining,
    -- Convert blocks to size
    pg_size_pretty((blocks_total - blocks_done) * 8192) AS size_remaining,
    pg_size_pretty(blocks_total * 8192) AS total_size,
    pg_size_pretty(blocks_done * 8192) AS size_done,
    
    tuples_done,
    tuples_total,
    abs(tuples_total - tuples_done) AS tuples_remaining,
    
    -- Progress percentage
    CASE 
        WHEN blocks_total > 0 
        THEN round(100.0 * blocks_done / blocks_total, 2)
        ELSE 0 
    END AS progress_pct
FROM pg_stat_progress_create_index;
