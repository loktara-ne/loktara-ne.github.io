-- Loktara · v22 — Valider les comptes restés « en attente de confirmation d'e-mail »
-- À exécuter UNE fois dans Supabase > SQL Editor, APRÈS avoir désactivé
-- « Confirm email » (Authentication > Sign In / Providers > Email).
-- Effet : les inscrits qui n'ont jamais reçu ou ouvert le lien peuvent se connecter.
-- Ne touche ni aux mots de passe, ni aux profils, ni aux données chiffrées.

-- 1) Liste des comptes concernés (pour voir avant de valider)
select email, created_at
from auth.users
where email_confirmed_at is null
order by created_at desc;

-- 2) Validation
update auth.users
set email_confirmed_at = now()
where email_confirmed_at is null;

-- 3) Contrôle : doit afficher 0
select count(*) as comptes_encore_en_attente
from auth.users
where email_confirmed_at is null;
