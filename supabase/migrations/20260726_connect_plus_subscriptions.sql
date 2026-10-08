-- CONNECT+ : liaison abonnement App Store / Google Play ↔ compte utilisateur
-- Empêche d'activer un abo Apple sur un autre compte que celui d'origine.

CREATE TABLE IF NOT EXISTS connect_plus_subscriptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  purchase_token text NOT NULL,
  platform text NOT NULL CHECK (platform IN ('android', 'ios')),
  product_id text NOT NULL DEFAULT 'connectplus_monthly',
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT connect_plus_subscriptions_purchase_token_key UNIQUE (purchase_token),
  CONSTRAINT connect_plus_subscriptions_user_platform_key UNIQUE (user_id, platform)
);

CREATE INDEX IF NOT EXISTS connect_plus_subscriptions_user_id_idx
  ON connect_plus_subscriptions (user_id);

ALTER TABLE connect_plus_subscriptions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS connect_plus_subscriptions_select_own
  ON connect_plus_subscriptions;
CREATE POLICY connect_plus_subscriptions_select_own
  ON connect_plus_subscriptions
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid());

-- free | owned | other
CREATE OR REPLACE FUNCTION public.connect_plus_subscription_status(p_purchase_token text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  owner uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Unauthorized';
  END IF;

  IF p_purchase_token IS NULL OR length(trim(p_purchase_token)) = 0 THEN
    RAISE EXCEPTION 'purchase_token required';
  END IF;

  SELECT s.user_id INTO owner
  FROM connect_plus_subscriptions s
  WHERE s.purchase_token = trim(p_purchase_token);

  IF owner IS NULL THEN
    RETURN 'free';
  END IF;

  IF owner = auth.uid() THEN
    RETURN 'owned';
  END IF;

  RETURN 'other';
END;
$$;

REVOKE ALL ON FUNCTION public.connect_plus_subscription_status(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.connect_plus_subscription_status(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.register_connect_plus_subscription(
  p_user_id uuid,
  p_purchase_token text,
  p_platform text,
  p_product_id text DEFAULT 'connectplus_monthly'
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL OR auth.uid() <> p_user_id THEN
    RAISE EXCEPTION 'Unauthorized';
  END IF;

  IF p_purchase_token IS NULL OR length(trim(p_purchase_token)) = 0 THEN
    RAISE EXCEPTION 'purchase_token required';
  END IF;

  IF p_platform NOT IN ('android', 'ios') THEN
    RAISE EXCEPTION 'Invalid platform';
  END IF;

  -- Un token déjà lié à un autre compte → conflit
  IF EXISTS (
    SELECT 1
    FROM connect_plus_subscriptions
    WHERE purchase_token = trim(p_purchase_token)
      AND user_id <> p_user_id
  ) THEN
    RAISE EXCEPTION 'Subscription already linked to another account';
  END IF;

  INSERT INTO connect_plus_subscriptions (
    user_id,
    purchase_token,
    platform,
    product_id,
    updated_at
  )
  VALUES (
    p_user_id,
    trim(p_purchase_token),
    p_platform,
    COALESCE(NULLIF(trim(p_product_id), ''), 'connectplus_monthly'),
    now()
  )
  ON CONFLICT (user_id, platform)
  DO UPDATE SET
    purchase_token = EXCLUDED.purchase_token,
    product_id = EXCLUDED.product_id,
    updated_at = now();
END;
$$;

REVOKE ALL ON FUNCTION public.register_connect_plus_subscription(uuid, text, text, text)
  FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.register_connect_plus_subscription(uuid, text, text, text)
  TO authenticated;
