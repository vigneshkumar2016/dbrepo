SELECT
    :'HOST' as vip,
    COALESCE(sa.datname, 'N/A') AS datname,
    COALESCE(pg_size_pretty(pg_database_size(sa.datname)), 'N/A') AS dbsize,
    COALESCE(sa.pid::text, 'N/A') AS pid,
    COALESCE(sa.wait_event, 'N/A') AS wait_event,
    COALESCE(sa.state, 'N/A') AS activity_state,
    COALESCE(age(now(), sa.backend_start)::text, 'N/A') AS since,
    ss.subname AS subscription_name,
    ss.pid AS subscription_pid,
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
    COALESCE((NOW() - sa.query_start)::text, 'N/A') AS query_duration
FROM pg_stat_subscription ss
LEFT JOIN pg_stat_activity sa
    ON ss.pid = sa.pid
LEFT JOIN pg_stat_progress_copy pc
    ON ss.pid = pc.pid
WHERE ss.subname LIKE '%_sub%';
