-- Extension : les admins (ADM minimum) peuvent supprimer n'importe quel commentaire.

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
