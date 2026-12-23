SELECT
    sa.datname as db,
    rs.slot_name,
    rs.slot_type,
    COALESCE(rs.active::text, 'N/A') AS active,
    COALESCE(rs.active_pid::text, 'N/A') AS active_pid,
    COALESCE(sr.state, 'N/A') AS replication_state,
    COALESCE(sr.write_lag::text, 'N/A') AS write_lag,
    COALESCE(sr.flush_lag::text, 'N/A') AS flush_lag,
    COALESCE(sr.replay_lag::text, 'N/A') AS replay_lag,
    COALESCE(pc.command, 'N/A') AS copy_command,
    COALESCE(pc.type, 'N/A') AS copy_type,
    COALESCE(pc.bytes_processed::text, 'N/A') AS bytes_processed,
    COALESCE(pc.bytes_total::text, 'N/A') AS bytes_total,
    COALESCE(
        CASE 
            WHEN pc.bytes_total > 0 
            THEN ROUND((pc.bytes_processed::numeric / pc.bytes_total) * 100, 2)::text
            ELSE NULL 
        END, 'N/A') AS pct_complete,
    COALESCE(sa.state, 'N/A') AS activity_state,
    COALESCE(sa.wait_event, 'N/A') AS wait_event,
    COALESCE((NOW() - sa.query_start)::text, 'N/A') AS query_duration
FROM pg_replication_slots rs
LEFT JOIN pg_stat_replication sr
    ON rs.active_pid = sr.pid
    AND sr.application_name LIKE '%_sub%'
LEFT JOIN pg_stat_progress_copy pc 
    ON rs.active_pid = pc.pid
LEFT JOIN pg_stat_activity sa 
    ON rs.active_pid = sa.pid
WHERE rs.slot_name LIKE '%_sub';
