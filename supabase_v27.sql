-- =====================================================================
--  LOKTARA — version 27 : « Où trouver » complété pour Niamey
--  (imagerie, dentistes, maternités, cliniques)
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (peut être relancé sans risque : ni doublon, ni fiche modifiée écrasée).
--
--  Tout vient de pages publiques, citées dans « source ». Aucun numéro ni
--  aucune position n'est inventé : ce qui manque reste vide.
--  Les lieux s'affichent « à confirmer » jusqu'à la vérification d'un soignant.
-- =====================================================================
begin;
-- ---------- 1. Examens et coordonnées des lieux déjà présents ----------
-- Seules les fiches encore dans leur état d'origine sont complétées.
update public.annuaire a set
    quartier = coalesce(v.quartier, a.quartier), tel = coalesce(v.tel, a.tel), horaires = coalesce(v.horaires, a.horaires),
    offres = v.offres, source = v.source, maj_le = now()
  from (values
  ('Polyclinique Magori'::text, 'Clinique pluridisciplinaire', null::text, null::text, '24 h/24, 7 j/7', 'IRM, scanner, radiographie, échographie, écho-Doppler, mammographie, ostéodensitométrie, hystérographie, radiographie dentaire, laboratoire, cardiologie interventionnelle, clinique pluridisciplinaire', 'polycliniquemagori.org ; goafricaonline.com (12/2026)'),
  ('Clinique médicale Afoua'::text, '', 'Issa Béri, rue de la Maggia', '+227 92 93 01 05 / 20 75 34 39', '24 h/24, 7 j/7', 'Scanner, radiographie, échographie Doppler, mammographie, laboratoire, maternité, gynécologie, pédiatrie, cardiologie, ophtalmologie', 'cliniqueafoua.com (12/2026)'),
  ('Clinique Gamkalley'::text, 'Urgences, examens courants, transferts', null::text, null::text, null::text, 'Radiographie, échographie, urgences, examens courants, transferts', 'clinique-gamkalley-niger.com ; ministère japonais des Affaires étrangères (12/2026)'),
  ('Clinique Jean Kaba'::text, 'Consultations, spécialistes sur rendez-vous', null::text, null::text, null::text, 'Radiologie, échographie, écho-Doppler, endoscopie, laboratoire, gynécologie-obstétrique, pédiatrie, chirurgie, réanimation 24 h/24, spécialistes sur rendez-vous', 'clinique-kaba.com ; ministère japonais des Affaires étrangères (12/2026)'),
  ('Hôpital National de Niamey'::text, 'Urgences, hospitalisation, spécialités', null::text, null::text, null::text, 'Scanner, IRM (à confirmer), radiographie, écho-Doppler, endoscopie, urgences, hospitalisation, spécialités', 'hnniamey.wordpress.com (2022) ; Le Sahel (06/2025) ; goafricaonline.com'),
  ('Hôpital Général de Référence'::text, 'Urgences, hospitalisation, spécialités', 'Tchangarey, derrière l''école de la Gendarmerie', '+227 81 32 32 96 / 90 37 06 05', null::text, 'IRM, scanner, radiologie, urgences, hospitalisation, spécialités', 'hgr.ne ; Le Sahel (06/2025)')
  ) as v(nom, avant, quartier, tel, horaires, offres, source)
 where a.nom = v.nom and lower(a.ville) = 'niamey' and coalesce(a.offres, '') = v.avant;

update public.annuaire set tel = '+227 20 73 35 50 / 20 73 34 14', source = 'goafricaonline.com ; vfmatch.org (12/2026)', maj_le = now()
 where nom = 'Maternité Issaka Gazobi' and tel = '+227 20 73 35 50';
update public.annuaire set tel = '+227 96 97 44 97 / 20 73 20 34', source = 'showroomafrica.com ; goafricaonline.com (12/2026)', maj_le = now()
 where nom = 'Cabinet dentaire Tafadeck' and tel = '+227 96 97 44 97';

-- ---------- 2. Nouveaux lieux ----------
insert into public.annuaire(type, nom, secteur, ville, quartier, tel, horaires, offres, source, nb_confirm, confirme_le, cree_par)
select v.type, v.nom, nullif(v.secteur, ''), 'Niamey', nullif(v.quartier, ''), nullif(v.tel, ''), nullif(v.horaires, ''), v.offres, v.source, 0, now(), null
  from (values
  ('hopital', 'Hôpital National Amirou Boubacar Diallo (Lamordé)', 'public', 'Rue 002 Université, Commune V', '+227 20 31 68 78', 'Imagerie : 24 h/24 du lundi au vendredi, garde le week-end', 'Scanner, radiographie, échographie, hystérographie, lavement baryté', 'hopitalnationalabd.com ; ANP (06/2025)'),
  ('hopital', 'Hôpital ophtalmologique Makka', '', 'Boulevard Mali Béro', '', '', 'Ophtalmologie', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('clinique', 'Clinique Médicale Dicko', 'prive', 'Sonuci', '+227 85 67 00 40 / 89 65 56 56', 'Urgences 24 h/24, 7 j/7', 'Échographie, écho-Doppler, échographie obstétricale 3D et 4D, radiologie, laboratoire, maternité, gynécologie, pédiatrie, cardiologie, traumatologie', 'cliniquedicko.com (12/2026)'),
  ('clinique', 'Clinique Médicale Route Filingué', 'prive', 'Niamey 2000, route de Filingué', '+227 96 26 37 01', '24 h/24, 7 j/7', 'Échographie obstétricale et pelvienne, laboratoire, consultations, hospitalisation', 'cliniqueroutefilingue.com (12/2026)'),
  ('clinique', 'Polyclinique Koira Kano', 'prive', 'Koira Kano, route de Tillabéri, rue KK-65', '+227 20 75 53 27', '', 'Cardiologie, médecine générale', 'vfmatch.org ; goafricaonline.com (12/2026)'),
  ('clinique', 'Clinique Alissa', 'prive', 'Avenue Morou Karma', '+227 20 72 57 66', '', '', 'goafricaonline.com ; mbaniger.com (12/2026)'),
  ('clinique', 'Polyclinique Rayua', 'prive', 'Koira Kano, rue KK-85', '+227 20 74 35 35', '', '', 'mbaniger.com, centres conventionnés (12/2026)'),
  ('clinique', 'Clinique Martaba', 'prive', 'Rue YN-138', '+227 20 75 45 00', '', '', 'mbaniger.com, centres conventionnés (12/2026)'),
  ('clinique', 'Clinique Zana', 'prive', '', '+227 20 35 25 40', '', '', 'mbaniger.com, centres conventionnés (12/2026)'),
  ('clinique', 'Clinique Lumière', 'prive', 'Boulevard Issa Korombé', '+227 20 34 03 88', '', '', 'mbaniger.com, centres conventionnés (12/2026)'),
  ('clinique', 'Clinique Mamar Kassaï', 'prive', '', '+227 84 91 20 80', '', '', 'mbaniger.com, centres conventionnés (12/2026)'),
  ('clinique', 'Clinique Djoliba', 'prive', '', '+227 20 38 01 66', '', '', 'mbaniger.com, centres conventionnés (12/2026)'),
  ('clinique', 'Clinique Niima', 'prive', 'Avenue de Dosso', '+227 20 35 00 54', '', '', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('clinique', 'Clinique Médicale Innovation', 'prive', '', '+227 88 35 08 35 / 80 29 57 20', '', '', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('clinique', 'Polyclinique Wanagari', 'prive', 'Boulevard Mali Béro', '', '24 h/24, 7 j/7', '', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('imagerie', 'Cabinet d''imagerie médicale Dr Goza Ali', 'prive', 'Rue CI-23', '', '', 'Imagerie médicale', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('dentiste', 'Cabinet dentaire Kubeyni', 'prive', 'Château 1, derrière Cobra-Azar', '+227 20 72 79 69', '', 'Soins dentaires', 'medpages.info ; showroomafrica.com (12/2026)'),
  ('dentiste', 'Cabinet dentaire Éclat', 'prive', '', '+227 81 82 83 06', '', 'Soins dentaires, prothèses dentaires', 'Page Facebook du cabinet (12/2026)'),
  ('dentiste', 'Cabinet dentaire La Couronne', 'prive', 'Avenue des Pompiers', '+227 20 74 37 32', '', 'Soins dentaires', 'nigeryp.com ; OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('dentiste', 'Cabinet dentaire Ivoire', 'prive', '', '+227 20 73 24 91', '', 'Soins dentaires', 'nigeryp.com (2015) ; numéro à confirmer'),
  ('dentiste', 'Cabinet dentaire Janine Koberet', 'prive', '', '+227 20 72 40 29', '', 'Soins dentaires', 'africaphonebooks.com ; nigeryp.com ; numéro à confirmer'),
  ('dentiste', 'Cabinet dentaire Bala Saratou', 'prive', '', '+227 20 73 54 73', '', 'Soins dentaires', 'nigeryp.com ; numéro à confirmer'),
  ('dentiste', 'Cabinet dentaire Dan Atto', 'prive', 'Rue Chétima Madou', '', '', 'Soins dentaires', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('dentiste', 'Cabinet dentaire Le Sourire', 'prive', 'Avenue du Daoura', '', '', 'Soins dentaires', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('maternite', 'Maternité Boukoki', 'public', 'Boukoki', '+227 20 73 47 70', '', 'Accouchement', 'africaphonebooks.com ; numéro à confirmer'),
  ('maternite', 'Maternité Lamordé', 'public', 'Lamordé', '+227 20 73 39 52', '', 'Accouchement', 'africaphonebooks.com ; numéro à confirmer'),
  ('maternite', 'Maternité Madina', 'public', 'Madina', '+227 20 74 00 93', '', 'Accouchement', 'africaphonebooks.com ; numéro à confirmer'),
  ('maternite', 'Maternité Poudrière', 'public', 'Avenue du Canada, Poudrière', '', '24 h/24, 7 j/7', 'Accouchement', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('maternite', 'Maternité Yantala', 'public', 'Avenue du Kawar, Yantala', '', '', 'Accouchement', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)'),
  ('special', 'Centre national de lutte contre le cancer (CNLC)', 'public', '', '', '', 'Cancérologie', 'ANP (06/2025)'),
  ('special', 'Centre national dermato-lèpre', '', 'Avenue Kaocen', '', '', 'Dermatologie, lèpre', 'OpenStreetMap, rues-niger.openalfa.com (12/2026)')
  ) as v(type, nom, secteur, quartier, tel, horaires, offres, source)
 where not exists (select 1 from public.annuaire a where lower(a.nom) = lower(v.nom) and lower(a.ville) = 'niamey');

commit;

-- Vérification : nombre de lieux par type, et lieux qui annoncent de l'imagerie
select (select string_agg(type || ' ' || n, ', ' order by type) from (select type, count(*) n from public.annuaire where not masque group by type) t) as lieux,
       (select count(*) from public.annuaire where not masque and (type = 'imagerie' or offres ~* 'scanner|IRM|radiograph|radiologie|chograph|cho-doppler|mammograph')) as avec_imagerie;
