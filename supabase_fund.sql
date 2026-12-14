-- ระบบ "รายละเอียดเงินรุ่น" (การเรียกเก็บเงิน / สวัสดิการ / ยอดเงินคงเหลือ)
--
-- รันครั้งเดียวใน Supabase SQL Editor (รันซ้ำได้ปลอดภัย: สร้างเฉพาะที่ยังไม่มี และใส่ข้อมูลเริ่มต้นเฉพาะตอนตารางยังว่าง)
-- ไม่แตะตารางเดิมของระบบเลือกตำแหน่ง (users / positions / logs / config) — ใช้แค่อ่านเพื่อตรวจสิทธิ์
--
-- ความปลอดภัย:
--   * เปิด RLS และไม่สร้าง policy ให้ตารางเงิน → เปิดตารางตรง ๆ ด้วย anon key ไม่ได้เลย
--   * อ่าน/เขียนได้ผ่านฟังก์ชันด้านล่างเท่านั้น ซึ่งตรวจสิทธิ์ที่ฝั่งเซิร์ฟเวอร์:
--       - อ่านได้: สมาชิกรุ่น (รหัสประจำตัวใน users.code หรือบัญชี LINE ที่ผูกไว้) หรือ Admin PIN
--       - แก้ไขได้: Admin PIN (config.admin_pass) หรือผู้ใช้ที่ users.is_admin = true

create table if not exists public.fund_items (
  id          bigserial primary key,
  kind        text not null check (kind in ('COLLECTION', 'WELFARE')),  -- COLLECTION = การเรียกเก็บเงิน, WELFARE = สวัสดิการ
  title       text not null,
  amount      numeric(12,2),            -- COLLECTION: เก็บคนละกี่บาท | WELFARE: วงเงินช่วยเหลือ
  description text,
  conditions  text,                     -- เงื่อนไข (ใช้กับสวัสดิการเป็นหลัก)
  due_date    date,
  sort_order  int not null default 0,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.fund_transactions (
  id         bigserial primary key,
  tx_date    date not null default current_date,
  kind       text not null check (kind in ('IN', 'OUT', 'RESERVE')),    -- รับ / จ่าย / หักสำรองไว้ (เช่น เลี้ยงรุ่น)
  title      text not null,
  amount     numeric(12,2) not null check (amount > 0),
  note       text,
  created_at timestamptz not null default now()
);

alter table public.fund_items        enable row level security;
alter table public.fund_transactions enable row level security;
revoke all on public.fund_items, public.fund_transactions from anon, authenticated;
revoke all on sequence public.fund_items_id_seq, public.fund_transactions_id_seq from anon, authenticated;

-- ---------- ตรวจสิทธิ์ (ใช้ภายในเท่านั้น) ----------
-- p_auth = {"secret": "<รหัสประจำตัวหรือ Admin PIN>", "line_user_id": "<LINE userId>"}
-- คืนค่า 'ADMIN' | 'MEMBER' | null
create or replace function public.fund_role(p_auth jsonb)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_secret text := nullif(trim(coalesce(p_auth->>'secret', '')), '');
  v_line   text := nullif(trim(coalesce(p_auth->>'line_user_id', '')), '');
  v_admin  boolean;
  v_count  int := 0;
begin
  if v_secret is not null and v_secret = (select trim(admin_pass::text) from public.config where id = 1) then
    return 'ADMIN';
  end if;

  select count(*), coalesce(bool_or(u.is_admin), false) into v_count, v_admin
  from public.users u
  where (v_secret is not null and trim(u.code::text) = v_secret)
     or (v_line   is not null and u.line_user_id::text = v_line);

  if v_count > 0 then
    return case when v_admin then 'ADMIN' else 'MEMBER' end;
  end if;
  return null;
end;
$$;
revoke all on function public.fund_role(jsonb) from public, anon, authenticated;

-- ---------- อ่านข้อมูลทั้งหมด ----------
create or replace function public.fund_get(p_auth jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_role text := public.fund_role(p_auth);
  v_in numeric; v_out numeric; v_reserve numeric;
begin
  if v_role is null then
    return jsonb_build_object('status', 'DENIED');
  end if;

  select coalesce(sum(amount) filter (where kind = 'IN'), 0),
         coalesce(sum(amount) filter (where kind = 'OUT'), 0),
         coalesce(sum(amount) filter (where kind = 'RESERVE'), 0)
    into v_in, v_out, v_reserve
  from public.fund_transactions;

  return jsonb_build_object(
    'status', 'OK',
    'role', v_role,
    'total_in', v_in,
    'total_out', v_out,
    'balance', v_in - v_out,                 -- เงินในรุ่น
    'reserved', v_reserve,                   -- หักสำรองไว้
    'available', v_in - v_out - v_reserve,   -- คงเหลือหลังหักสำรอง
    'items', coalesce((
      select jsonb_agg(to_jsonb(i) order by i.sort_order, i.id)
      from public.fund_items i
      where v_role = 'ADMIN' or i.active
    ), '[]'::jsonb),
    'transactions', coalesce((
      select jsonb_agg(to_jsonb(t) order by t.tx_date desc, t.id desc)
      from public.fund_transactions t
    ), '[]'::jsonb)
  );
end;
$$;

-- ---------- แก้ไข (Admin เท่านั้น) ----------
create or replace function public.fund_save_item(p_auth jsonb, p_item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id bigint := nullif(p_item->>'id', '')::bigint;
begin
  if public.fund_role(p_auth) is distinct from 'ADMIN' then
    return jsonb_build_object('status', 'DENIED');
  end if;

  if v_id is null then
    insert into public.fund_items (kind, title, amount, description, conditions, due_date, sort_order, active)
    values (
      p_item->>'kind',
      trim(p_item->>'title'),
      nullif(p_item->>'amount', '')::numeric,
      nullif(trim(coalesce(p_item->>'description', '')), ''),
      nullif(trim(coalesce(p_item->>'conditions', '')), ''),
      nullif(p_item->>'due_date', '')::date,
      coalesce(nullif(p_item->>'sort_order', '')::int, 0),
      coalesce((p_item->>'active')::boolean, true)
    );
  else
    update public.fund_items set
      kind        = p_item->>'kind',
      title       = trim(p_item->>'title'),
      amount      = nullif(p_item->>'amount', '')::numeric,
      description = nullif(trim(coalesce(p_item->>'description', '')), ''),
      conditions  = nullif(trim(coalesce(p_item->>'conditions', '')), ''),
      due_date    = nullif(p_item->>'due_date', '')::date,
      sort_order  = coalesce(nullif(p_item->>'sort_order', '')::int, sort_order),
      active      = coalesce((p_item->>'active')::boolean, active)
    where id = v_id;
  end if;
  return jsonb_build_object('status', 'OK');
end;
$$;

create or replace function public.fund_delete_item(p_auth jsonb, p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.fund_role(p_auth) is distinct from 'ADMIN' then
    return jsonb_build_object('status', 'DENIED');
  end if;
  delete from public.fund_items where id = p_id;
  return jsonb_build_object('status', 'OK');
end;
$$;

create or replace function public.fund_save_tx(p_auth jsonb, p_tx jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id bigint := nullif(p_tx->>'id', '')::bigint;
begin
  if public.fund_role(p_auth) is distinct from 'ADMIN' then
    return jsonb_build_object('status', 'DENIED');
  end if;

  if v_id is null then
    insert into public.fund_transactions (tx_date, kind, title, amount, note)
    values (
      coalesce(nullif(p_tx->>'tx_date', '')::date, current_date),
      p_tx->>'kind',
      trim(p_tx->>'title'),
      (p_tx->>'amount')::numeric,
      nullif(trim(coalesce(p_tx->>'note', '')), '')
    );
  else
    update public.fund_transactions set
      tx_date = coalesce(nullif(p_tx->>'tx_date', '')::date, tx_date),
      kind    = p_tx->>'kind',
      title   = trim(p_tx->>'title'),
      amount  = (p_tx->>'amount')::numeric,
      note    = nullif(trim(coalesce(p_tx->>'note', '')), '')
    where id = v_id;
  end if;
  return jsonb_build_object('status', 'OK');
end;
$$;

create or replace function public.fund_delete_tx(p_auth jsonb, p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  if public.fund_role(p_auth) is distinct from 'ADMIN' then
    return jsonb_build_object('status', 'DENIED');
  end if;
  delete from public.fund_transactions where id = p_id;
  return jsonb_build_object('status', 'OK');
end;
$$;

grant execute on function
  public.fund_get(jsonb),
  public.fund_save_item(jsonb, jsonb),
  public.fund_delete_item(jsonb, bigint),
  public.fund_save_tx(jsonb, jsonb),
  public.fund_delete_tx(jsonb, bigint)
to anon, authenticated;

-- ---------- ข้อมูลเริ่มต้น (จากตัวเลขที่ผู้ดูแลส่งมา) ----------
-- 529,727 = เงินในรุ่นหลังหักสุภาพรรณ | หักไว้เลี้ยงรุ่น 300,000 | คงเหลือ 229,727
-- ใส่เฉพาะตอนตารางว่าง; วันที่ตั้งเป็นวันที่รันไฟล์นี้ แก้ได้จากหน้าเว็บ (Admin)
insert into public.fund_transactions (tx_date, kind, title, amount, note)
select current_date, 'IN', 'ยอดเงินรุ่นคงเหลือ (หลังหักสุภาพรรณ)', 529727, 'ยอดยกมาตั้งต้น'
where not exists (select 1 from public.fund_transactions);

insert into public.fund_transactions (tx_date, kind, title, amount, note)
select current_date, 'RESERVE', 'หักไว้เลี้ยงรุ่น', 300000, 'กันเงินไว้สำหรับงานเลี้ยงรุ่น'
where (select count(*) from public.fund_transactions) = 1
  and not exists (select 1 from public.fund_transactions where kind = 'RESERVE');

-- ตรวจผล: ควรได้ balance 529727 / reserved 300000 / available 229727
select
  coalesce(sum(amount) filter (where kind = 'IN'), 0) - coalesce(sum(amount) filter (where kind = 'OUT'), 0) as balance,
  coalesce(sum(amount) filter (where kind = 'RESERVE'), 0) as reserved,
  coalesce(sum(amount) filter (where kind = 'IN'), 0) - coalesce(sum(amount) filter (where kind = 'OUT'), 0)
    - coalesce(sum(amount) filter (where kind = 'RESERVE'), 0) as available
from public.fund_transactions;
