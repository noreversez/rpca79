-- แท็บ "เอกสารสำคัญ" ให้แอดมินเพิ่ม/แก้ไข/ลบลิงก์เอกสารเองได้
--
-- ต้องรัน supabase_fund.sql มาก่อน (ใช้ฟังก์ชัน fund_role() ตรวจสิทธิ์ร่วมกัน)
-- รันซ้ำได้ปลอดภัย: สร้างเฉพาะที่ยังไม่มี และใส่ 3 เอกสารตั้งต้นเฉพาะตอนตารางยังว่าง
--
--   * เปิด RLS ไม่มี policy → เปิดตารางตรง ๆ ด้วย anon key ไม่ได้
--   * อ่านได้: สมาชิกรุ่น (รหัสประจำตัว / LINE ที่ผูกไว้) หรือ Admin   * แก้ไขได้: Admin เท่านั้น
--   * ลิงก์เอกสารจึงไม่อยู่ในโค้ดสาธารณะของเว็บอีกต่อไป

create table if not exists public.cohort_docs (
  id         bigserial primary key,
  title      text not null,
  url        text not null check (url ~* '^https?://'),
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

alter table public.cohort_docs enable row level security;
revoke all on public.cohort_docs from anon, authenticated;
revoke all on sequence public.cohort_docs_id_seq from anon, authenticated;

create or replace function public.docs_get(p_auth jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text := public.fund_role(p_auth);
begin
  if v_role is null then
    return jsonb_build_object('status', 'DENIED');
  end if;
  return jsonb_build_object(
    'status', 'OK',
    'role', v_role,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'title', d.title, 'url', d.url, 'sort_order', d.sort_order)
                       order by d.sort_order, d.id)
      from public.cohort_docs d
    ), '[]'::jsonb)
  );
end;
$$;

create or replace function public.docs_save(p_auth jsonb, p_doc jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id    bigint := nullif(p_doc->>'id', '')::bigint;
  v_title text   := trim(coalesce(p_doc->>'title', ''));
  v_url   text   := trim(coalesce(p_doc->>'url', ''));
begin
  if public.fund_role(p_auth) is distinct from 'ADMIN' then
    return jsonb_build_object('status', 'DENIED');
  end if;
  if v_title = '' or v_url !~* '^https?://' then
    return jsonb_build_object('status', 'INVALID');
  end if;

  if v_id is null then
    insert into public.cohort_docs (title, url, sort_order)
    values (v_title, v_url,
            coalesce(nullif(p_doc->>'sort_order', '')::int, (select coalesce(max(sort_order), 0) + 1 from public.cohort_docs)));
  else
    update public.cohort_docs set
      title      = v_title,
      url        = v_url,
      sort_order = coalesce(nullif(p_doc->>'sort_order', '')::int, sort_order)
    where id = v_id;
  end if;
  return jsonb_build_object('status', 'OK');
end;
$$;

create or replace function public.docs_delete(p_auth jsonb, p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.fund_role(p_auth) is distinct from 'ADMIN' then
    return jsonb_build_object('status', 'DENIED');
  end if;
  delete from public.cohort_docs where id = p_id;
  return jsonb_build_object('status', 'OK');
end;
$$;

grant execute on function
  public.docs_get(jsonb),
  public.docs_save(jsonb, jsonb),
  public.docs_delete(jsonb, bigint)
to anon, authenticated;

-- เอกสารตั้งต้น 3 ฉบับ (เฉพาะตอนตารางว่าง)
insert into public.cohort_docs (title, url, sort_order)
select v.title, v.url, v.ord
from (values
  ('แต่งตั้ง ร.ต.ต.',            'https://drive.google.com/file/d/1bf3zHjhEruMyA-ki9AxNtptGOzwf141-/view', 1),
  ('แต่งตั้ง ร.ต.ท.',            'https://drive.google.com/file/d/1W5nFu_L4eV3yQF_4zQYpOlNAoY8nyBAN/view', 2),
  ('คำสั่งให้ไปปฏิบัติหน้าที่',     'https://drive.google.com/file/d/1aQyi9RMVQzWo1mZVeWuJpMq2Nyiu8o7c/view', 3)
) as v(title, url, ord)
where not exists (select 1 from public.cohort_docs);

-- ตรวจผล: ควรได้ 3 แถว
select id, title, sort_order from public.cohort_docs order by sort_order, id;
