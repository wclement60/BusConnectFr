-- Corrige les erreurs RLS sur storage.objects (INSERT/upsert).
-- L'API Storage fait INSERT ... ON CONFLICT DO UPDATE : il faut des politiques UPDATE
-- en plus des politiques INSERT. Certaines politiques manquaient aussi pour
-- mouvement-social-files et user-avatars.

-- Buckets utilisés par l'app
INSERT INTO storage.buckets (id, name, public)
VALUES
    ('user-avatars', 'user-avatars', true),
    ('mouvement-social-files', 'mouvement-social-files', true),
    ('network-banner-files', 'network-banner-files', true),
    ('info-images', 'info-images', true),
    ('ticket-attachments', 'ticket-attachments', true)
ON CONFLICT (id) DO UPDATE SET public = EXCLUDED.public;

-- user-avatars (upsert avatar : x-upsert)
DROP POLICY IF EXISTS "Public read user avatars" ON storage.objects;
CREATE POLICY "Public read user avatars"
    ON storage.objects FOR SELECT
    USING (bucket_id = 'user-avatars');

DROP POLICY IF EXISTS "Authenticated upload user avatars" ON storage.objects;
CREATE POLICY "Authenticated upload user avatars"
    ON storage.objects FOR INSERT
    TO authenticated
    WITH CHECK (
        bucket_id = 'user-avatars'
        AND auth.uid()::text = (storage.foldername(name))[1]
    );

DROP POLICY IF EXISTS "Authenticated update user avatars" ON storage.objects;
CREATE POLICY "Authenticated update user avatars"
    ON storage.objects FOR UPDATE
    TO authenticated
    USING (
        bucket_id = 'user-avatars'
        AND auth.uid()::text = (storage.foldername(name))[1]
    )
    WITH CHECK (
        bucket_id = 'user-avatars'
        AND auth.uid()::text = (storage.foldername(name))[1]
    );

DROP POLICY IF EXISTS "Authenticated delete user avatars" ON storage.objects;
CREATE POLICY "Authenticated delete user avatars"
    ON storage.objects FOR DELETE
    TO authenticated
    USING (
        bucket_id = 'user-avatars'
        AND auth.uid()::text = (storage.foldername(name))[1]
    );

-- mouvement-social-files
DROP POLICY IF EXISTS "Allow upload of mouvement social files" ON storage.objects;
DROP POLICY IF EXISTS "Allow read of mouvement social files" ON storage.objects;
DROP POLICY IF EXISTS "Allow delete of mouvement social files" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated update mouvement social files" ON storage.objects;

CREATE POLICY "Allow upload of mouvement social files"
    ON storage.objects FOR INSERT
    TO authenticated
    WITH CHECK (bucket_id = 'mouvement-social-files');

CREATE POLICY "Allow read of mouvement social files"
    ON storage.objects FOR SELECT
    USING (bucket_id = 'mouvement-social-files');

CREATE POLICY "Authenticated update mouvement social files"
    ON storage.objects FOR UPDATE
    TO authenticated
    USING (bucket_id = 'mouvement-social-files')
    WITH CHECK (bucket_id = 'mouvement-social-files');

CREATE POLICY "Allow delete of mouvement social files"
    ON storage.objects FOR DELETE
    TO authenticated
    USING (bucket_id = 'mouvement-social-files');

-- network-banner-files
DROP POLICY IF EXISTS "Authenticated update network banner files" ON storage.objects;
CREATE POLICY "Authenticated update network banner files"
    ON storage.objects FOR UPDATE
    TO authenticated
    USING (bucket_id = 'network-banner-files')
    WITH CHECK (bucket_id = 'network-banner-files');

-- info-images
DROP POLICY IF EXISTS "Authenticated update info images" ON storage.objects;
CREATE POLICY "Authenticated update info images"
    ON storage.objects FOR UPDATE
    TO authenticated
    USING (bucket_id = 'info-images')
    WITH CHECK (bucket_id = 'info-images');

-- ticket-attachments
DROP POLICY IF EXISTS "Authenticated update ticket attachments" ON storage.objects;
CREATE POLICY "Authenticated update ticket attachments"
    ON storage.objects FOR UPDATE
    TO authenticated
    USING (bucket_id = 'ticket-attachments')
    WITH CHECK (bucket_id = 'ticket-attachments');
