-- Bucket public pour horaires bus pre-calcules (pilote STAR, extensible multi-reseaux).
-- Alimente par scripts/bus/upload.js (CI bus-pilot-star.yml).

INSERT INTO storage.buckets (id, name, public)
VALUES ('bus-data', 'bus-data', true)
ON CONFLICT (id) DO UPDATE SET public = EXCLUDED.public;

DROP POLICY IF EXISTS "Public read bus data" ON storage.objects;
CREATE POLICY "Public read bus data"
    ON storage.objects FOR SELECT
    USING (bucket_id = 'bus-data');
