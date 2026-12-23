SELECT
    datname as database_name,
    CASE
        WHEN numbackends > 0 THEN 'Currently in use'
        WHEN xact_commit + xact_rollback > 0 THEN 'Has transaction history'
        WHEN blks_read + blks_hit > 0 THEN 'Has been accessed'
        ELSE 'No recorded activity'
    END as usage_status,
    numbackends as active_connections,
    xact_commit + xact_rollback as total_transactions,
    age(now(), stats_reset) as stats_since
FROM pg_stat_database 
WHERE datname IS NOT NULL AND datname NOT IN ('postgres', 'template0', 'template1', 'admindb')
ORDER BY numbackends DESC, (xact_commit + xact_rollback) DESC;
