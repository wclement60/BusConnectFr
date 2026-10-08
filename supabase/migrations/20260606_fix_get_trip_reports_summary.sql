-- Corrige l'erreur 42803 : la sous-requête utilisait ur.network_id / ur.trip_id
-- hors du GROUP BY externe. L'app TUM contourne déjà cette RPC, mais bus-connect
-- (et d'autres clients) l'appellent encore.

CREATE OR REPLACE FUNCTION public.get_trip_reports_summary(
    p_network_id TEXT,
    p_trip_id TEXT,
    p_report_date DATE DEFAULT CURRENT_DATE
)
RETURNS TABLE (
    stop_id TEXT,
    stop_sequence INTEGER,
    delay_reports_count BIGINT,
    cancelled_reports_count BIGINT,
    not_arrived_reports_count BIGINT,
    crowded_reports_count BIGINT,
    early_reports_count BIGINT,
    on_time_reports_count BIGINT,
    avg_delay_minutes NUMERIC,
    total_reports BIGINT,
    most_common_report_type TEXT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        ur.stop_id,
        ur.stop_sequence,
        COUNT(*) FILTER (WHERE ur.report_type = 'delay') AS delay_reports_count,
        COUNT(*) FILTER (WHERE ur.report_type = 'cancelled') AS cancelled_reports_count,
        COUNT(*) FILTER (WHERE ur.report_type = 'not_arrived') AS not_arrived_reports_count,
        COUNT(*) FILTER (WHERE ur.report_type = 'crowded') AS crowded_reports_count,
        COUNT(*) FILTER (WHERE ur.report_type = 'early') AS early_reports_count,
        COUNT(*) FILTER (WHERE ur.report_type = 'on_time') AS on_time_reports_count,
        AVG(ur.delay_minutes) AS avg_delay_minutes,
        COUNT(*) AS total_reports,
        (
            SELECT ur2.report_type
            FROM user_reports ur2
            WHERE ur2.network_id = p_network_id
              AND ur2.trip_id = p_trip_id
              AND ur2.stop_id = ur.stop_id
              AND ur2.report_date = p_report_date
            GROUP BY ur2.report_type
            ORDER BY COUNT(*) DESC
            LIMIT 1
        ) AS most_common_report_type
    FROM user_reports ur
    WHERE ur.network_id = p_network_id
      AND ur.trip_id = p_trip_id
      AND ur.report_date = p_report_date
    GROUP BY ur.stop_id, ur.stop_sequence
    ORDER BY ur.stop_sequence;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;
