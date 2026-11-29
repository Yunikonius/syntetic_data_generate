-- ============================================================================
-- gp-data-map: Format Detection
-- Platform: Greenplum 6 / PostgreSQL 9.4.26
-- ============================================================================
-- Detects common data formats in text columns and returns match ratios.
-- ============================================================================

-- Detect all known formats for a given column
-- Returns: format_name, match_count, match_ratio (0..100)
CREATE OR REPLACE FUNCTION gpdm_detect_formats(
    p_schema text,
    p_table  text,
    p_col    text
) RETURNS TABLE (
    format_name   text,
    pattern       text,
    match_count   bigint,
    match_ratio   numeric
) AS $$
DECLARE
    v_total bigint;
    v_patterns record;
    v_count bigint;
    v_ratio numeric;
    -- Format definitions: (name, regex_pattern)
    -- Order matters: more specific patterns first
    FORMAT_DEFS CONSTANT TABLE (fname text, fpat text) AS VALUES
        ('email',              '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'),
        ('uuid_v4',            '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'),
        ('uuid_any',           '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'),
        ('ipv4',               '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'),
        ('ipv6',               '^[0-9a-fA-F:]+$'),
        ('phone_intl',         '^\+?[1-9]\d{6,14}$'),
        ('phone_paren',        '^\(\d{3}\)\s?\d{3}[-.]?\d{4}$'),
        ('ssn',                '^\d{3}-?\d{2}-?\d{4}$'),
        ('zip_us',             '^\d{5}(-\d{4})?$'),
        ('iso_date',           '^\d{4}-\d{2}-\d{2}$'),
        ('iso_datetime',       '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}'),
        ('iso_datetime_tz',    '^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}[\+\-]'),
        ('unix_ts',            '^[0-9]{10,13}$'),
        ('unix_ts_ms',         '^[0-9]{13}$'),
        ('currency',           '^\$?\s?\d{1,3}(,\d{3})*(\.\d{2})?$'),
        ('percentage',         '^\d+(\.\d+)?\s?%$'),
        ('url_http',           '^https?://[A-Za-z0-9.-]+'),
        ('url_any',            '^https?://|^www\.'),
        ('hex',                '^0x[0-9a-fA-F]+$'),
        ('hex_str',            '^[0-9a-fA-F]+$'),
        ('ip_port',            '^\d{1,3}(\.\d{1,3}){3}:\d+$'),
        ('mac_addr',           '^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$'),
        ('semver',             '^\d+\.\d+\.\d+(-[a-zA-Z0-9.]+)?$'),
        ('all_digits',         '^\d+$'),
        ('alphanumeric',       '^[A-Za-z0-9]+$'),
        ('positive_int',       '^\d+$'),
        ('negative_int',       '^-\d+$'),
        ('positive_float',     '^\d+\.\d+$'),
        ('negative_float',     '^-\d+\.\d+$'),
        ('scientific',         '^[+-]?\d+(\.\d+)?[eE][+-]?\d+$'),
        ('json_like',          '^[{[]'),
        ('html_tag',           '^<[/a-zA-Z][^>]*>$'),
        ('base64',             '^[A-Za-z0-9+/]{20,}={0,2}$')
    ;
BEGIN
    -- Get total non-NULL count
    EXECUTE format(
        'SELECT count(*) FROM %I.%I WHERE %I IS NOT NULL',
        p_schema, p_table, p_col
    ) INTO v_total;

    IF v_total = 0 THEN
        -- Nothing to analyze
        RETURN;
    END IF;

    FOR v_patterns IN SELECT * FROM FORMAT_DEFS LOOP
        EXECUTE format(
            $q$
            SELECT count(*) FROM %I.%I
            WHERE %I IS NOT NULL AND %I ~ %L
            $q$,
            p_schema, p_table, p_col, p_col, v_patterns.fpat
        ) INTO v_count;

        v_ratio := round((v_count::numeric / v_total) * 100, 4);

        -- Only return formats with > 50% match (likely the dominant format)
        -- or > 10% match (secondary format)
        IF v_ratio > 50 OR v_ratio > 10 THEN
            format_name  := v_patterns.fname;
            pattern      := v_patterns.fpat;
            match_count  := v_count;
            match_ratio  := v_ratio;
            RETURN NEXT;
        END IF;
    END LOOP;
END;
$$ LANGUAGE plpgsql STABLE;

-- Convenience: detect formats with threshold parameter
CREATE OR REPLACE FUNCTION gpdm_detect_formats_filtered(
    p_schema text,
    p_table  text,
    p_col    text,
    p_min_ratio numeric DEFAULT 5.0
) RETURNS TABLE (
    format_name   text,
    pattern       text,
    match_count   bigint,
    match_ratio   numeric
) AS $$
    SELECT * FROM gpdm_detect_formats(p_schema, p_table, p_col)
    WHERE match_ratio >= p_min_ratio;
$$ LANGUAGE sql STABLE;
