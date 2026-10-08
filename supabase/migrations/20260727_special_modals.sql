-- Modales spéciales app-wide (ex. Facebook), déclenchables par l'admin pour tous.

CREATE TABLE IF NOT EXISTS public.special_modals (
  id text PRIMARY KEY,
  title text NOT NULL,
  subtitle text,
  is_active boolean NOT NULL DEFAULT false,
  campaign_version integer NOT NULL DEFAULT 0,
  last_triggered_at timestamptz,
  last_triggered_by uuid,
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.special_modals (id, title, subtitle)
VALUES (
  'facebook_follow',
  'Suivez-nous sur Facebook',
  'Soyez au courant des actualités de vos réseaux.'
)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.special_modals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read special_modals" ON public.special_modals;
CREATE POLICY "Public read special_modals"
  ON public.special_modals
  FOR SELECT
  USING (true);

DROP POLICY IF EXISTS "Authenticated update special_modals" ON public.special_modals;
CREATE POLICY "Authenticated update special_modals"
  ON public.special_modals
  FOR UPDATE
  TO authenticated
  USING (true)
  WITH CHECK (true);

-- Incrémente la campagne : tous les appareils revoient la modale une fois.
-- Les droits admin sont contrôlés côté app (admin.modals.manage).
CREATE OR REPLACE FUNCTION public.trigger_special_modal(p_id text)
RETURNS SETOF public.special_modals
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  RETURN QUERY
  UPDATE public.special_modals
  SET
    is_active = true,
    campaign_version = campaign_version + 1,
    last_triggered_at = now(),
    last_triggered_by = auth.uid(),
    updated_at = now()
  WHERE id = p_id
  RETURNING *;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Special modal not found: %', p_id;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.trigger_special_modal(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.trigger_special_modal(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.deactivate_special_modal(p_id text)
RETURNS SETOF public.special_modals
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  RETURN QUERY
  UPDATE public.special_modals
  SET
    is_active = false,
    updated_at = now()
  WHERE id = p_id
  RETURNING *;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Special modal not found: %', p_id;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.deactivate_special_modal(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.deactivate_special_modal(text) TO authenticated;
