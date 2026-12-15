-- Regions derived from a FITS header: the region must be the image footprint,
-- never the rest of the sky.
--
-- Test images: 100 x 100 pixels, TAN projection, 0.001 deg/pixel, reference
-- pixel at the image centre, so each image spans about +/-0.05 deg in RA and
-- Dec around its centre. Both pixel parities are tested (CD1_1 < 0 is the
-- usual east-left orientation; CD1_1 > 0 is mirrored), because the parity
-- decides the order in which the boundary vertices come out of AST.

CREATE EXTENSION pgast;

-- Build a FITS header string (80-character cards, concatenated).
CREATE FUNCTION test_header(crval1 float8, crval2 float8, cd1_1 float8)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT string_agg(rpad(card, 80), '' ORDER BY n)
    FROM unnest(ARRAY[
        'SIMPLE  =                    T',
        'BITPIX  =                  -32',
        'NAXIS   =                    2',
        'NAXIS1  =                  100',
        'NAXIS2  =                  100',
        'CTYPE1  = ''RA---TAN''',
        'CTYPE2  = ''DEC--TAN''',
        'CRPIX1  =                 50.5',
        'CRPIX2  =                 50.5',
        format('CRVAL1  = %20s', crval1),
        format('CRVAL2  = %20s', crval2),
        format('CD1_1   = %20s', cd1_1),
        'CD1_2   =                  0.0',
        'CD2_1   =                  0.0',
        'CD2_2   =                0.001',
        'END'
    ]) WITH ORDINALITY AS t(card, n)
$$;

CREATE TABLE images (name text, header text);
INSERT INTO images VALUES
    ('east_left', test_header(150, 2, -0.001)),
    ('mirrored',  test_header(150, 2,  0.001));

-- Point in the header-derived region.
SELECT name,
       pgast_point_in_polygon(150.0,  2.0,  header) AS centre,
       pgast_point_in_polygon(150.04, 2.04, header) AS near_corner,
       pgast_point_in_polygon(151.0,  2.0,  header) AS one_deg_east,
       pgast_point_in_polygon(240.0,  2.0,  header) AS ninety_deg_away
FROM images ORDER BY name;

-- The polygon returned by pgast_bounding_polygon must describe the same
-- footprint when it is read back as a polygon.
SELECT name,
       pgast_point_in_polygon(150.0,  2.0,  pgast_bounding_polygon(header)) AS centre,
       pgast_point_in_polygon(151.0,  2.0,  pgast_bounding_polygon(header)) AS one_deg_east,
       pgast_point_in_polygon(240.0,  2.0,  pgast_bounding_polygon(header)) AS ninety_deg_away,
       -- box(polygon) is the polygon's stored bounding box, which PostgreSQL's
       -- polygon operators (e.g. &&) read; it must be filled in.
       box(pgast_bounding_polygon(header)) @> point '(150, 2)' AS stored_box_contains_centre
FROM images ORDER BY name;

-- Overlap of a stored footprint with a header-derived region.
SELECT a.name AS polygon_of, b.name AS header_of,
       pgast_icrs_polygon_overlaps_hdu(pgast_bounding_polygon(a.header), b.header) AS same_place,
       pgast_icrs_polygon_overlaps_hdu(pgast_bounding_polygon(a.header),
                                       test_header(160, 2, -0.001)) AS ten_deg_away
FROM images a CROSS JOIN images b ORDER BY a.name, b.name;

-- Bounding circle: centred on the image, radius = half the diagonal,
-- 0.05 * sqrt(2) = 0.0707 deg.
SELECT name,
       round((center(pgast_bounding_circle(header)))[0]::numeric, 3) AS ra,
       round((center(pgast_bounding_circle(header)))[1]::numeric, 3) AS dec,
       round(radius(pgast_bounding_circle(header))::numeric, 3) AS radius
FROM images ORDER BY name;

-- A footprint larger than half the sky: 300 x 150 pixels, CAR projection,
-- 1 deg/pixel, centred on (0, 0), so it spans RA -150..+150 and Dec -75..+75.
-- (180, 0) lies in the 60-degree gap between its east and west edges. AST
-- stores such a polygon negated, so pgast_bounding_polygon must return the
-- vertices in the order that describes the footprint, not the gap.
CREATE FUNCTION test_header_big() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT string_agg(rpad(card, 80), '' ORDER BY n)
    FROM unnest(ARRAY[
        'SIMPLE  =                    T',
        'BITPIX  =                  -32',
        'NAXIS   =                    2',
        'NAXIS1  =                  300',
        'NAXIS2  =                  150',
        'CTYPE1  = ''RA---CAR''',
        'CTYPE2  = ''DEC--CAR''',
        'CRPIX1  =                150.5',
        'CRPIX2  =                 75.5',
        'CRVAL1  =                  0.0',
        'CRVAL2  =                  0.0',
        'CDELT1  =                 -1.0',
        'CDELT2  =                  1.0',
        'END'
    ]) WITH ORDINALITY AS t(card, n)
$$;

SELECT pgast_point_in_polygon(0.0,   0.0, test_header_big()) AS centre,
       pgast_point_in_polygon(180.0, 0.0, test_header_big()) AS in_gap,
       pgast_point_in_polygon(0.0,   0.0, pgast_bounding_polygon(test_header_big())) AS polygon_centre,
       pgast_point_in_polygon(180.0, 0.0, pgast_bounding_polygon(test_header_big())) AS polygon_in_gap;

-- Whether a wide polygon gets a bounding circle does not depend on which
-- vertex comes first (the circle itself can: AST approximates it): both
-- cyclic orders of this triangle (same orientation, same region) give a
-- circle, and each contains all three vertices.
SELECT o.label,
       bool_and(pgast_distance(center(c.circle), v.p) <= radius(c.circle) + 1e-9) AS contains_vertices
FROM (VALUES ('order_a', polygon '((257,13),(175,5),(333,7))'),
             ('order_b', polygon '((175,5),(333,7),(257,13))')) AS o(label, poly)
CROSS JOIN LATERAL (SELECT pgast_bounding_circle(o.poly) AS circle) c
CROSS JOIN (VALUES (point '(257,13)'), (point '(175,5)'), (point '(333,7)')) AS v(p)
GROUP BY o.label ORDER BY o.label;

-- A header in another celestial system: results are still ICRS. The image
-- is centred on Galactic (l, b) = (0, 0), which is ICRS (RA, Dec) =
-- (266.40499, -28.93617) (IAU definition of the Galactic system).
CREATE FUNCTION test_header_galactic() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT replace(replace(test_header(0, 0, -0.001),
                           '''RA---TAN''', '''GLON-TAN'''),
                   '''DEC--TAN''', '''GLAT-TAN''')
$$;

SELECT pgast_point_in_polygon(266.40499, -28.93617, test_header_galactic()) AS icrs_centre,
       pgast_point_in_polygon(0.0, 0.0, test_header_galactic()) AS galactic_numbers,
       round((center(pgast_bounding_circle(test_header_galactic())))[0]::numeric, 3) AS circle_ra,
       round((center(pgast_bounding_circle(test_header_galactic())))[1]::numeric, 3) AS circle_dec,
       pgast_point_in_polygon(266.40499, -28.93617, pgast_bounding_polygon(test_header_galactic())) AS polygon_icrs_centre;

-- pgast_cutout with the Galactic header: the requested centre is ICRS. A
-- 36 arcsec (0.01 deg) cutout around the image centre must contain that
-- centre and not a point 0.02 deg away.
SELECT pgast_point_in_polygon(266.40499, -28.93617,
           pgast_cutout(test_header_galactic(), 266.40499, -28.93617, 36.0)) AS cutout_centre,
       pgast_point_in_polygon(266.40499, -28.91617,
           pgast_cutout(test_header_galactic(), 266.40499, -28.93617, 36.0)) AS cutout_0p02_north;

-- pgast_cutout must describe the box, not the rest of the sky, at both
-- pixel parities: a 36 arcsec box around the image centre contains the
-- centre and not a point 90 deg away. (Not the antipode: AST's
-- point-in-polygon test gets the near-exact antipode of a small polygon
-- wrong; see AI/ast_polygon_orientation.md.)
SELECT name,
       pgast_point_in_polygon(150.0, 2.0, pgast_cutout(header, 150.0, 2.0, 36.0)) AS cutout_centre,
       pgast_point_in_polygon(240.0, 2.0, pgast_cutout(header, 150.0, 2.0, 36.0)) AS cutout_ninety_deg_away
FROM images ORDER BY name;

-- The box is at least the requested size on each side, also when the
-- position is not at a pixel centre: (150, 2.0009) is 0.4 pixel from one.
-- Sides measured on the sky from the corners: RA extent times cos(Dec),
-- and the Dec extent, in arcsec.
SELECT name,
       width(box(c)) * cos(radians(2.0)) * 3600 >= 37.44 AS wide_enough,
       height(box(c)) * 3600 >= 37.44 AS tall_enough,
       width(box(c)) * cos(radians(2.0)) * 3600 < 37.44 + 2 * 3.6 AS width_within_two_pixels,
       height(box(c)) * 3600 < 37.44 + 2 * 3.6 AS height_within_two_pixels
FROM (SELECT name, pgast_cutout(header, 150.0, 2.0009, 37.44) AS c FROM images) t
ORDER BY name;

-- Errors. Each is caught and reported as SQLSTATE, message, and whether the
-- DETAIL carries AST's own message, recognised by an AST routine name such as
-- "astRead(" (the text is AST's, so only its presence is tested). Bad input is 22023 invalid_parameter_value.
-- The errors must also not leave AST's (global) error status set: if they
-- did, every later call in the same session would silently do nothing, so
-- a valid header is tested after them. 'RA---QQQ' is not a projection code.
CREATE FUNCTION test_error(query text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
    state text; message text; detail text;
BEGIN
    EXECUTE query;
    RETURN 'no error';
EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS state = RETURNED_SQLSTATE, message = MESSAGE_TEXT, detail = PG_EXCEPTION_DETAIL;
    RETURN state || ': ' || message
           || CASE WHEN detail ~ 'ast[A-Z][A-Za-z0-9]*\(' THEN ' [DETAIL: AST message]' ELSE '' END;
END
$$;

SELECT test_error($q$SELECT pgast_bounding_polygon(replace(test_header(150, 2, -0.001), '''RA---TAN''', '''RA---QQQ'''))$q$) AS unknown_projection;
SELECT test_error($q$SELECT pgast_bounding_polygon(replace(test_header(150, 2, -0.001), 'NAXIS1  =                  100', 'NAXIS1  =                ''abc'''))$q$) AS malformed_naxis1;
SELECT test_error($q$SELECT pgast_cutout(replace(test_header(150, 2, -0.001), '''RA---TAN''', '''RA---QQQ'''), 150.0, 2.0, 36.0)$q$) AS cutout_unknown_projection;
-- SIN projection centred on (0, 0) covers only the hemisphere within 90 deg
-- of (0, 0); at 0.6366 deg/pixel its limb is 90 pixels from the centre. A
-- 36 arcsec box at RA 80 (1.4 pixels inside the limb) must contain its
-- centre; a 30 deg box there reaches about RA 95, beyond the limb, so its
-- corners have no pixel coordinates: an error, not a polygon of infinities.
CREATE FUNCTION test_header_sin() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT string_agg(rpad(card, 80), '' ORDER BY n)
    FROM unnest(ARRAY['SIMPLE  =                    T', 'BITPIX  =                  -32', 'NAXIS   =                    2',
                      'NAXIS1  =                  180', 'NAXIS2  =                  180',
                      'CTYPE1  = ''RA---SIN''', 'CTYPE2  = ''DEC--SIN''',
                      'CRPIX1  =                 90.5', 'CRPIX2  =                 90.5',
                      'CRVAL1  =                  0.0', 'CRVAL2  =                  0.0',
                      'CDELT1  =         -0.636619772', 'CDELT2  =          0.636619772', 'END'])
         WITH ORDINALITY AS t(card, n)
$$;
SELECT pgast_point_in_polygon(80.0, 0.0, pgast_cutout(test_header_sin(), 80.0, 0.0, 36.0)) AS sin_small_box_near_limb;
SELECT test_error($q$SELECT pgast_cutout(test_header_sin(), 80.0, 0.0, 108000.0)$q$) AS sin_box_past_limb;
-- No bounding circle for a region on the far side of its boundary: the
-- larger-than-half-sky footprint, and a box listed in the order that
-- describes the rest of the sky. (AST's disc would describe the 60-deg gap
-- and the 0.014-deg box respectively.)
SELECT test_error($q$SELECT pgast_bounding_circle(test_header_big())$q$) AS big_footprint_circle;
SELECT test_error($q$SELECT pgast_bounding_circle(polygon '((149.99,1.99),(150.01,1.99),(150.01,2.01),(149.99,2.01))')$q$) AS rest_of_sky_circle;
SELECT pgast_point_in_polygon(150.0, 2.0, test_header(150, 2, -0.001)) AS centre_after_error;

-- A header with an alternate WCS that AST cannot read. SPHEREx level-2
-- images (2040 x 2040 pixels, TAN-SIP, public data) carry the sky WCS as the
-- primary description and a wavelength WCS as alternate 'W' with
-- CTYPEiW = 'WAVE-TAB', which needs a lookup table that is not in the header.
-- AST rejects the whole header unless the FitsChan attribute IgnoreBadAlt is
-- set; the footprint comes from the primary description only. The cards below
-- are the image's WCS cards, alternate A and alternate W, verbatim.
-- Expected corners: astropy 8.0.2, WCS(header).all_pix2world at the pixel
-- edges (0-based -0.5 and 2039.5).
CREATE FUNCTION test_header_alt_tab() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT string_agg(rpad(card, 80), '' ORDER BY n)
    FROM unnest(ARRAY[
        'XTENSION= ''IMAGE''',
        'BITPIX  = -32',
        'NAXIS   = 2',
        'NAXIS1  = 2040',
        'NAXIS2  = 2040',
        'PCOUNT  = 0',
        'GCOUNT  = 1',
        'RADESYS = ''ICRS''',
        'WCSAXES = 2',
        'CRPIX1  = 1020.5',
        'CRPIX2  = 1020.5',
        'PC1_1   = 0.00157363580735',
        'PC1_2   = -0.000730390856714',
        'PC2_1   = -0.000672148877176',
        'PC2_2   = -0.00154457742148',
        'CDELT1  = 1.0',
        'CDELT2  = 1.0',
        'CUNIT1  = ''deg''',
        'CUNIT2  = ''deg''',
        'CTYPE1  = ''RA---TAN-SIP''',
        'CTYPE2  = ''DEC--TAN-SIP''',
        'CRVAL1  = 158.733255037',
        'CRVAL2  = 45.4623085037',
        'LONPOLE = 180.0',
        'LATPOLE = 45.4623085037',
        'A_ORDER = 3',
        'A_0_0   = 0.467385030457',
        'A_0_1   = 0.000261843419292',
        'A_0_2   = -1.41362989816E-06',
        'A_0_3   = -1.19331893644E-11',
        'A_1_0   = -0.000498827652972',
        'A_1_1   = 4.17337812719E-06',
        'A_1_2   = 6.12291839035E-10',
        'A_2_0   = -1.61066890453E-06',
        'A_2_1   = -1.3543135683E-10',
        'A_3_0   = 5.90584514735E-10',
        'B_ORDER = 3',
        'B_0_0   = -1.0245648633',
        'B_0_1   = 7.48951103727E-05',
        'B_0_2   = 1.95671168845E-06',
        'B_0_3   = 4.47900530068E-10',
        'B_1_0   = -0.000632668851469',
        'B_1_1   = -6.71264469056E-07',
        'B_1_2   = -5.59127571747E-11',
        'B_2_0   = 6.66745539249E-06',
        'B_2_1   = 6.51662222317E-10',
        'B_3_0   = 2.03757922583E-11',
        'AP_ORDER= 3',
        'AP_0_0  = -0.465824879988',
        'AP_0_1  = -0.000256891936687',
        'AP_0_2  = 1.41040977733E-06',
        'AP_0_3  = 5.66982186005E-13',
        'AP_1_0  = 0.000492104747344',
        'AP_1_1  = -4.15780407614E-06',
        'AP_1_2  = -5.78503144242E-10',
        'AP_2_0  = 1.60459148731E-06',
        'AP_2_1  = 9.3019949253E-11',
        'AP_3_0  = -5.56563615615E-10',
        'BP_ORDER= 3',
        'BP_0_0  = 1.01916954975',
        'BP_0_1  = -8.02548547386E-05',
        'BP_0_2  = -1.94349955839E-06',
        'BP_0_3  = -4.37609808302E-10',
        'BP_1_0  = 0.000639968899047',
        'BP_1_1  = 6.64833239802E-07',
        'BP_1_2  = 2.91751969844E-11',
        'BP_2_0  = -6.65258373299E-06',
        'BP_2_1  = -5.66634674452E-10',
        'BP_3_0  = -4.71308300477E-11',
        'WCSAXESA= 2',
        'CRPIX1A = 1.0',
        'CRPIX2A = 1.0',
        'CDELT1A = 1.0',
        'CDELT2A = 1.0',
        'CUNIT1A = ''pixel''',
        'CUNIT2A = ''pixel''',
        'CTYPE1A = ''LINEAR''',
        'CTYPE2A = ''LINEAR''',
        'CRVAL1A = 0.0',
        'CRVAL2A = 0.0',
        'LATPOLEA= 90.0',
        'WCSNAMEA= ''0-based active pixel coordinates''',
        'WCSAXESW= 2',
        'WCSNAMEW= ''Approximated per-pixel wavelength and bandwidth''',
        'CNAME1W = ''Wavelength''',
        'CNAME2W = ''Bandwidth''',
        'CRPIX1W = 1',
        'CRPIX2W = 1',
        'CDELT1W = 1',
        'CDELT2W = 1',
        'CUNIT1W = ''um''',
        'CUNIT2W = ''um''',
        'CTYPE1W = ''WAVE-TAB''',
        'CTYPE2W = ''WAVE-TAB''',
        'CRVAL1W = 1',
        'CRVAL2W = 1',
        'PV1_3W  = 1',
        'PV2_3W  = 2',
        'PS1_0W  = ''WCS-WAVE''',
        'PS2_0W  = ''WCS-WAVE''',
        'PS1_1W  = ''VALUES''',
        'PS2_1W  = ''VALUES''',
        'PS1_2W  = ''X''',
        'PS2_2W  = ''Y''',
        'END'
    ]) WITH ORDINALITY AS t(card, n)
$$;

CREATE TABLE alt_tab_corners (corner point);
INSERT INTO alt_tab_corners VALUES
    ('(157.4507533, 47.7042085)'), ('(162.1117778, 46.2962327)'),
    ('(159.9095048, 43.1826456)'), ('(155.4112004, 44.5131616)');

-- Each expected corner lies within 0.3 arcsec of a returned vertex.
SELECT count(*) AS corners,
       bool_and(d < 0.3 / 3600) AS each_within_0p3_arcsec
FROM (SELECT corner,
             (SELECT min(pgast_distance(corner[0], corner[1], point(m[1]::float8, m[2]::float8)))
              FROM regexp_matches(pgast_bounding_polygon(test_header_alt_tab())::text,
                                  '\(([^(),]+),([^(),]+)\)', 'g') AS r(m)) AS d
      FROM alt_tab_corners) t;

-- The bounding circle contains all four corners, and its radius is at most
-- 1% more than the largest distance from its centre to a corner.
SELECT bool_and(d <= r + 1e-9) AS contains_corners,
       max(r) <= 1.01 * max(d) AS tight
FROM (SELECT radius(c) AS r, pgast_distance(center(c), corner) AS d
      FROM (SELECT pgast_bounding_circle(test_header_alt_tab()) AS c) x, alt_tab_corners) t;

-- pgast_point_in_polygon on the header itself: the image centre is inside,
-- a point 10 degrees away is not.
SELECT pgast_point_in_polygon(158.733255037, 45.4623085037, test_header_alt_tab()) AS centre,
       pgast_point_in_polygon(168.733255037, 45.4623085037, test_header_alt_tab()) AS ten_deg_away;

-- SPHEREx level-2 FLAGS: a tile-compressed image stored as a BINTABLE
-- (ZIMAGE = T). NAXIS1/NAXIS2 are the table's (8 x 2040); the image is
-- ZNAXIS1 x ZNAXIS2 = 2040 x 2040 and carries the same WCS as the IMAGE
-- extension above, so its footprint is that of test_header_alt_tab(): the
-- same four corners (astropy on the decompressed image's WCS). Sized from the
-- table it would be a strip.
CREATE FUNCTION test_header_flags() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT string_agg(rpad(card, 80), '' ORDER BY n) ||
           substr(test_header_alt_tab(), 7 * 80 + 1) -- the WCS cards, after the 7 structural cards
    FROM unnest(ARRAY[
        'XTENSION= ''BINTABLE''',
        'BITPIX  = 8',
        'NAXIS   = 2',
        'NAXIS1  = 8',
        'NAXIS2  = 2040',
        'PCOUNT  = 13437387',
        'GCOUNT  = 1',
        'TFIELDS = 1',
        'TTYPE1  = ''COMPRESSED_DATA''',
        'TFORM1  = ''1PB(7328)''',
        'ZIMAGE  = T',
        'ZTENSION= ''IMAGE''',
        'ZBITPIX = 32',
        'ZNAXIS  = 2',
        'ZNAXIS1 = 2040',
        'ZNAXIS2 = 2040',
        'ZPCOUNT = 0',
        'ZGCOUNT = 1',
        'ZCMPTYPE= ''RICE_1'''
    ]) WITH ORDINALITY AS t(card, n)
$$;

SELECT count(*) AS corners,
       bool_and(d < 0.3 / 3600) AS each_within_0p3_arcsec
FROM (SELECT corner,
             (SELECT min(pgast_distance(corner[0], corner[1], point(m[1]::float8, m[2]::float8)))
              FROM regexp_matches(pgast_bounding_polygon(test_header_flags())::text,
                                  '\(([^(),]+),([^(),]+)\)', 'g') AS r(m)) AS d
      FROM alt_tab_corners) t;
SELECT bool_and(d <= r + 1e-9) AS contains_corners,
       max(r) <= 1.01 * max(d) AS tight,
       max(r) > 2.4 AS image_sized
FROM (SELECT radius(c) AS r, pgast_distance(center(c), corner) AS d
      FROM (SELECT pgast_bounding_circle(test_header_flags()) AS c) x, alt_tab_corners) t;
SELECT pgast_point_in_polygon(158.733255037, 45.4623085037, test_header_flags()) AS centre,
       pgast_point_in_polygon(157.5, 47.5, test_header_flags()) AS near_corner_beyond_a_strip;

-- A table with no celestial WCS (SPHEREx EPSF: 8752 x 441, a table of
-- columns, no WCS keywords) has no sky footprint: NULL from every function,
-- not an error. The same for an image whose WCS has no sky axes (LINEAR).
CREATE FUNCTION test_header_epsf() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT string_agg(rpad(card, 80), '' ORDER BY n)
    FROM unnest(ARRAY[
        'XTENSION= ''BINTABLE''', 'BITPIX  = 8', 'NAXIS   = 2', 'NAXIS1  = 8752', 'NAXIS2  = 441',
        'PCOUNT  = 0', 'GCOUNT  = 1', 'TFIELDS = 2',
        'TTYPE1  = ''BINX''', 'TFORM1  = ''J''', 'TTYPE2  = ''EPSF''', 'TFORM2  = ''1089D''',
        'TDIM2   = ''(33,33)''', 'EXTNAME = ''EPSF''', 'DETECTOR= ''1''', 'DETCOORD= ''sky''', 'END'
    ]) WITH ORDINALITY AS t(card, n)
$$;
CREATE FUNCTION test_header_linear() RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT replace(replace(test_header(150, 2, -0.001), '''RA---TAN''', '''LINEAR  '''), '''DEC--TAN''', '''LINEAR   ''')
$$;
SELECT h.name,
       pgast_bounding_polygon(h.header) IS NULL AS polygon_null,
       pgast_bounding_circle(h.header) IS NULL AS circle_null,
       pgast_point_in_polygon(150.0, 2.0, h.header) IS NULL AS point_in_null,
       pgast_cutout(h.header, 150.0, 2.0, 36.0) IS NULL AS cutout_null,
       pgast_icrs_polygon_overlaps_hdu(polygon '((149,1),(151,1),(151,3),(149,3))', h.header) IS NULL AS overlaps_null
FROM (VALUES ('epsf', test_header_epsf()), ('linear', test_header_linear())) AS h(name, header) ORDER BY h.name;

-- A header that has celestial WCS keywords AST cannot read is still an error,
-- also in the shapes above: a tile-compressed image with an unknown
-- projection, and a table-shaped header (no ZIMAGE) with one.
SELECT test_error($q$SELECT pgast_bounding_polygon(replace(test_header_flags(), '''RA---TAN-SIP''', '''RA---QQQ-SIP'''))$q$) AS flags_unknown_projection;
SELECT test_error($q$SELECT pgast_bounding_polygon(replace(test_header_flags(), 'CRVAL1  = 158.733255037', 'CRVAL1  = ''abc''      '))$q$) AS flags_bad_crval;
SELECT test_error($q$SELECT pgast_cutout(replace(test_header_flags(), '''RA---TAN-SIP''', '''RA---QQQ-SIP'''), 158.7, 45.4, 36.0)$q$) AS flags_cutout_unknown_projection;
SELECT pgast_point_in_polygon(150.0, 2.0, test_header(150, 2, -0.001)) AS centre_after_errors;

-- A rectangular tile-compressed image whose both axes differ from the table's
-- (8 x 37): 200 x 100 pixels. Its footprint is that of the same image
-- uncompressed.
SELECT pgast_bounding_polygon(
         string_agg(rpad(card, 80), '' ORDER BY n) || substr(test_header(150, 2, -0.001), 5 * 80 + 1))::text
       = pgast_bounding_polygon(replace(test_header(150, 2, -0.001),
                                        'NAXIS1  =                  100', 'NAXIS1  =                  200'))::text
       AS compressed_rectangle_same_as_plain
FROM unnest(ARRAY['XTENSION= ''BINTABLE''', 'BITPIX  = 8', 'NAXIS   = 2', 'NAXIS1  = 8', 'NAXIS2  = 37',
                  'PCOUNT  = 0', 'GCOUNT  = 1', 'ZIMAGE  = T', 'ZNAXIS  = 2', 'ZNAXIS1 = 200', 'ZNAXIS2 = 100'])
     WITH ORDINALITY AS t(card, n);
