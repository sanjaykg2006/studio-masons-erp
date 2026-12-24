-- A vendor comes with its papers (0117): what is compulsory, who can read it,
-- and that it cannot be skipped or changed after approval.
begin;
\ir _helpers.psql
select plan(30);

select tests.person('buyer', tests.role('T Buyer', array['procurement.vendor:read', 'procurement.vendor:create', 'procurement.vendor:update']));
select tests.person('director', tests.role('T Director'));   -- approves vendors, no ticks
select tests.person('payer', tests.role('T Payer', array['finance.payment:issue']));
select tests.person('viewer', tests.role('T Viewer', array['procurement.vendor:read', 'finance.payment:read']));
select tests.person('senior', tests.role('T Senior', array['procurement.vendor:read', 'procurement.vendor:approve']));
select tests.stages('vendor', array[(select role_id from public.profiles where id = tests.uid('director'))]);
insert into storage.objects (bucket_id, name)
select 'vendor-docs', x from unnest(array['pan', 'gst', 'bank', 'aadhaar', 'msme', 'bank2']) x;
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;

create function pg_temp.files(p text[]) returns jsonb language sql immutable as $$
  select coalesce(jsonb_object_agg(k, jsonb_build_object('path', k, 'name', k || '.pdf')), '{}') from unnest(p) k $$;
create function pg_temp.input(p_change jsonb default '{}') returns jsonb language sql immutable as $$
  select '{"name": "Balaji", "type": "supplier", "ownership": "company", "pan": "abcde1234f", "gst": "29ABCDE1234F1Z5",
           "no_msme": true, "bank_holder": "Balaji", "bank_name": "HDFC", "bank_account_no": "0012345678901",
           "bank_ifsc": "hdfc0001234"}'::jsonb || p_change $$;
-- Tries to add a vendor; returns the message, or 'saved'.
create function pg_temp.try(p_input jsonb, p_files text[], p_vendor uuid default null) returns text language plpgsql as $$
begin
  perform public.save_vendor(p_vendor, p_input, pg_temp.files(p_files));
  raise exception 'saved';
exception when others then return sqlerrm;
end $$;
grant execute on all functions in schema pg_temp to authenticated;

-- ── What is compulsory ───────────────────────────────────────────────────────
select tests.login('buyer');
select throws_ok('insert into public.procurement_vendors (name) values (''Bare'')', '42501', null, 'a vendor cannot be added around the form');
select is(pg_temp.try(pg_temp.input(), array['pan','gst','bank']), 'saved', 'a company needs PAN, GST and bank, and can say it has no MSME');
select matches(pg_temp.try(pg_temp.input('{"ownership": ""}'), array['pan','gst','bank']), 'who owns', 'ownership must be chosen');
select matches(pg_temp.try(pg_temp.input(), array['gst','bank']), 'PAN card', 'the PAN card is compulsory');
select matches(pg_temp.try(pg_temp.input(), array['pan','bank']), 'GSTIN certificate', 'so is the GSTIN certificate');
select matches(pg_temp.try(pg_temp.input(), array['pan','gst']), 'cancelled cheque', 'and the bank proof');
select matches(pg_temp.try(pg_temp.input('{"bank_ifsc": ""}'), array['pan','gst','bank']), 'all four bank', 'with all the bank details');
select matches(pg_temp.try(pg_temp.input('{"gst": "29ZZZZZ1234F1Z5"}'), array['pan','gst','bank']), 'does not contain this PAN', 'a GSTIN for another PAN is refused');
select matches(pg_temp.try(pg_temp.input('{"no_msme": false}'), array['pan','gst','bank']), 'MSME', 'MSME needs its number, or the tick');
select matches(pg_temp.try(pg_temp.input('{"no_msme": false, "msme_number": "UDYAM-KR-03-0012345"}'), array['pan','gst','bank']), 'Attach the MSME', 'and its certificate');
select matches(pg_temp.try(pg_temp.input('{"ownership": "proprietorship"}'), array['pan','gst','bank']), 'last 4 digits', 'a single owner needs an Aadhaar');
select matches(pg_temp.try(pg_temp.input('{"ownership": "proprietorship", "aadhaar_last4": "123456789012"}'), array['pan','gst','bank','aadhaar']), 'only the last 4', 'a full Aadhaar number is refused');
select matches(pg_temp.try(pg_temp.input('{"ownership": "proprietorship", "aadhaar_last4": "9012"}'), array['pan','gst','bank']), 'masked copy', 'and its copy is needed');
select matches(pg_temp.try(pg_temp.input(), array['pan','gst','bank','aadhaar','nothere']), 'Unknown document', 'only the five kinds are taken');
select matches(public.save_vendor(null, pg_temp.input('{"ownership": "proprietorship", "aadhaar_last4": "9012"}'),
                                  pg_temp.files(array['pan','gst','bank','aadhaar'])) ->> 'id', '^[0-9a-f-]{36}$', 'a complete one is saved');
insert into t select 'v', id from public.procurement_vendors where name = 'Balaji';

-- ── Who can read it ──────────────────────────────────────────────────────────
select throws_like(format('select public.vendor_papers(''vendor'', %L)', pg_temp.v('v')), '%can''t open%', 'the buyer who added it cannot read the papers back');
select is((select count(*)::int from public.procurement_vendor_files) + (select count(*)::int from public.procurement_vendor_private), 0, 'nor from the tables');
select is((select papers from public.list_vendors()), array['aadhaar','bank','gst','pan'], 'but sees which are on file');
select tests.login('viewer');
select throws_like(format('select public.vendor_papers(''vendor'', %L)', pg_temp.v('v')), '%can''t open%', 'someone who only sees vendors and payments cannot');
select tests.login('director');
select is(public.vendor_papers('vendor', pg_temp.v('v')) ->> 'bank_account_no', '0012345678901', 'the approver can');
select is(public.vendor_papers('vendor', pg_temp.v('v')) ->> 'aadhaar_last4', '9012', 'including the Aadhaar''s last four');
select tests.login('payer');
select is((select count(*)::int from public.procurement_vendor_files), 4, 'and so can someone who makes payments');

-- ── Editing ──────────────────────────────────────────────────────────────────
select tests.login('buyer');
select is(pg_temp.try('{"name": "Balaji & Co", "ownership": "proprietorship", "pan": "ABCDE1234F", "gst": "29ABCDE1234F1Z5", "no_msme": true}', '{}', pg_temp.v('v')),
          'saved', 'details left blank on an edit are kept');
select matches(pg_temp.try(pg_temp.input('{"ownership": "proprietorship", "bank_account_no": "999999999999"}'), '{}', pg_temp.v('v')),
               'cancelled cheque', 'a new bank account needs new proof');
select is(public.save_vendor(pg_temp.v('v'), pg_temp.input(), '{"bank": {"path": "bank2", "name": "b.pdf"}}') -> 'remove',
          '["bank", "aadhaar"]'::jsonb, 'replaced files, and an Aadhaar no longer needed, are handed back for deleting');
select tests.logout();
select tests.approve('vendor', pg_temp.v('v'), array['director']);
select tests.login('buyer');
select matches(pg_temp.try(pg_temp.input(), array['bank'], pg_temp.v('v')), 'vendor is approved', 'after approval the buyer cannot change the bank account');
select matches(pg_temp.try('{"name": "Balaji", "ownership": "company", "pan": "ZZZZZ1234F", "gst": "29ZZZZZ1234F1Z5"}', '{}', pg_temp.v('v')), 'vendor is approved', 'nor the PAN');
select is(pg_temp.try('{"name": "Balaji", "trade": "Cement", "ownership": "company", "pan": "ABCDE1234F", "gst": "29ABCDE1234F1Z5"}', '{}', pg_temp.v('v')),
          'saved', 'but can still correct a phone number or trade');
select tests.login('senior');
select is(pg_temp.try(pg_temp.input(), array['bank'], pg_temp.v('v')), 'saved', 'someone who approves vendors can');
select tests.login('viewer');
select matches(pg_temp.try(pg_temp.input(), array['pan','gst','bank']), 'Not authorized', 'and nobody else adds vendors');
select tests.logout();

select * from finish();
rollback;
