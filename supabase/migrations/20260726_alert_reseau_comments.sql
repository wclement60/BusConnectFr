-- Commentaires publics sur les bandeaux alerte réseau (alert_reseau).
-- Affichage public : prénom + initiale du nom + avatar (dénormalisés à l'insert).

CREATE TABLE IF NOT EXISTS public.alert_reseau_comments (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    alert_reseau_id integer NOT NULL REFERENCES public.alert_reseau(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    body text NOT NULL,
    author_first_name text NOT NULL,
    author_last_initial text,
    author_avatar_url text,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT alert_reseau_comments_body_len
        CHECK (char_length(btrim(body)) >= 1 AND char_length(body) <= 1000)
);

CREATE INDEX IF NOT EXISTS idx_alert_reseau_comments_alert_id_created
    ON public.alert_reseau_comments (alert_reseau_id, created_at ASC);

ALTER TABLE public.alert_reseau_comments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read alert_reseau_comments" ON public.alert_reseau_comments;
CREATE POLICY "Public read alert_reseau_comments"
    ON public.alert_reseau_comments
    FOR SELECT
    USING (true);

DROP POLICY IF EXISTS "Authenticated insert own alert_reseau_comments" ON public.alert_reseau_comments;
CREATE POLICY "Authenticated insert own alert_reseau_comments"
    ON public.alert_reseau_comments
    FOR INSERT
    TO authenticated
    WITH CHECK (auth.uid() = user_id);

-- Auteur OU admin (ADM minimum : user_has_admin_access / modtools / rôle level >= 50)
DROP POLICY IF EXISTS "Authenticated delete own alert_reseau_comments" ON public.alert_reseau_comments;
DROP POLICY IF EXISTS "Authenticated delete alert_reseau_comments" ON public.alert_reseau_comments;
CREATE POLICY "Authenticated delete alert_reseau_comments"
    ON public.alert_reseau_comments
    FOR DELETE
    TO authenticated
    USING (
        auth.uid() = user_id
        OR COALESCE(public.user_has_admin_access(auth.uid()), false)
        OR EXISTS (
            SELECT 1 FROM public.users u
            WHERE u.id = auth.uid() AND COALESCE(u.modtools, 0) = 1
        )
        OR EXISTS (
            SELECT 1
            FROM public.user_role_assignments ura
            JOIN public.user_roles ur ON ur.id = ura.role_id
            WHERE ura.user_id = auth.uid()
              AND ur.level >= 50
        )
    );
