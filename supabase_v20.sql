-- =====================================================================
--  LOKTARA — version 20
--   Nouvelles spécialités : Endocrinologie, diabète et métabolisme
--   (endocrinologie) et Santé publique et épidémiologie (sante_publique)
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v19.sql ; peut être relancé sans risque)
-- =====================================================================

-- ---------- 1. Liste des spécialités acceptées ----------
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
               'rhumatologie','radiologie','neurologie',
               'ophtalmologie','gyneco_obstetrique','anatomopathologie',
               'mpr','dermatologie','chirurgie_viscerale',
               'endocrinologie','sante_publique') $$;

-- ---------- 2. Spécialités possibles d'un lieu de « Où trouver ? » ----------
alter table public.annuaire drop constraint if exists annuaire_specialites_check;
alter table public.annuaire add constraint annuaire_specialites_check check (
  specialites <@ array['pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
                       'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
                       'rhumatologie','radiologie','neurologie',
                       'ophtalmologie','gyneco_obstetrique','anatomopathologie',
                       'mpr','dermatologie','chirurgie_viscerale',
                       'endocrinologie','sante_publique']::text[]);

-- ---------- 3. Libellé des spécialités dans les notifications ----------
create or replace function public.push_spec_label(k text) returns text
language sql immutable as $$
  select case k when 'pediatrie' then 'pédiatrie' when 'infectiologie' then 'infectiologie' when 'nephrologie' then 'néphrologie'
    when 'pneumologie' then 'pneumologie' when 'cardiologie' then 'cardiologie' when 'traumatologie' then 'traumatologie-orthopédie'
    when 'chirurgie' then 'chirurgie' when 'hematologie' then 'hématologie' when 'medecine_interne' then 'médecine interne'
    when 'anesthesie' then 'anesthésie-réanimation' when 'urgences' then 'médecine d''urgence' when 'rhumatologie' then 'rhumatologie'
    when 'radiologie' then 'radiologie' when 'neurologie' then 'neurologie' when 'ophtalmologie' then 'ophtalmologie'
    when 'gyneco_obstetrique' then 'gynécologie-obstétrique' when 'anatomopathologie' then 'anatomie pathologique'
    when 'mpr' then 'médecine physique et réadaptation' when 'dermatologie' then 'dermatologie'
    when 'chirurgie_viscerale' then 'chirurgie viscérale'
    when 'endocrinologie' then 'endocrinologie' when 'sante_publique' then 'santé publique'
    else coalesce(k, '') end $$;

-- ---------- Vérification : les deux lignes doivent afficher true ----------
select public.specialite_ok('endocrinologie') as endocrino_ok,
       public.specialite_ok('sante_publique') as sante_publique_ok;
