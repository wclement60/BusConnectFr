-- Pièces jointes pour les bandeaux alerte réseau (alert_reseau).

CREATE TABLE IF NOT EXISTS public.alert_reseau_attachments (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    alert_reseau_id integer NOT NULL REFERENCES public.alert_reseau(id) ON DELETE CASCADE,
    file_name text NOT NULL,
    file_url text NOT NULL,
    file_type text,
    file_size integer,
    mime_type text,
    uploaded_by uuid REFERENCES auth.users(id),
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_alert_reseau_attachments_alert_id
    ON public.alert_reseau_attachments (alert_reseau_id);

ALTER TABLE public.alert_reseau_attachments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read alert_reseau_attachments" ON public.alert_reseau_attachments;
CREATE POLICY "Public read alert_reseau_attachments"
    ON public.alert_reseau_attachments
    FOR SELECT
    USING (true);

DROP POLICY IF EXISTS "Authenticated insert alert_reseau_attachments" ON public.alert_reseau_attachments;
CREATE POLICY "Authenticated insert alert_reseau_attachments"
    ON public.alert_reseau_attachments
    FOR INSERT
    TO authenticated
    WITH CHECK (true);

DROP POLICY IF EXISTS "Authenticated delete alert_reseau_attachments" ON public.alert_reseau_attachments;
CREATE POLICY "Authenticated delete alert_reseau_attachments"
    ON public.alert_reseau_attachments
    FOR DELETE
    TO authenticated
    USING (true);

-- Bucket storage public (lecture) — même modèle que mouvement-social-files.
INSERT INTO storage.buckets (id, name, public)
VALUES ('network-banner-files', 'network-banner-files', true)
ON CONFLICT (id) DO UPDATE SET public = EXCLUDED.public;

DROP POLICY IF EXISTS "Public read network banner files" ON storage.objects;
CREATE POLICY "Public read network banner files"
    ON storage.objects
    FOR SELECT
    USING (bucket_id = 'network-banner-files');

DROP POLICY IF EXISTS "Authenticated upload network banner files" ON storage.objects;
CREATE POLICY "Authenticated upload network banner files"
    ON storage.objects
    FOR INSERT
    TO authenticated
    WITH CHECK (bucket_id = 'network-banner-files');

DROP POLICY IF EXISTS "Authenticated delete network banner files" ON storage.objects;
CREATE POLICY "Authenticated delete network banner files"
    ON storage.objects
    FOR DELETE
    TO authenticated
    USING (bucket_id = 'network-banner-files');
