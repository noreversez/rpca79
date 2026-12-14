-- หน้าเงินรุ่น: เพิ่มหัวข้อ "ใช้เงินรุ่นในโอกาสใด" และ "เงื่อนไขการช่วยเหลือ"
--
-- ต้องรัน supabase_fund.sql มาก่อน (ไฟล์นี้แค่ขยายชนิดรายการใน fund_items ไม่แตะฟังก์ชันหรือยอดเงิน)
-- รันซ้ำได้ปลอดภัย

-- เดิม kind รับแค่ COLLECTION / WELFARE → เพิ่ม PURPOSE (ใช้ในโอกาสใด) และ CONDITION (เงื่อนไข)
alter table public.fund_items drop constraint if exists fund_items_kind_check;
alter table public.fund_items
  add constraint fund_items_kind_check
  check (kind in ('COLLECTION', 'WELFARE', 'PURPOSE', 'CONDITION'));

-- ข้อความตั้งต้นจากที่แจ้งมา (ใส่เฉพาะตอนยังไม่มีรายการสองชนิดนี้) — แก้/เพิ่ม/ลบได้จากหน้าเว็บ (Admin)
insert into public.fund_items (kind, title, description, sort_order)
select v.kind, v.title, v.description, v.ord
from (values
  ('PURPOSE',   'งานขาวดำ',                     null::text, 1),
  ('PURPOSE',   'งานที่เป็นภาพรวมของรุ่น',        null::text, 2),
  ('CONDITION', 'กรณีเกิดเหตุ',                  'เมื่อเกิดเหตุ รุ่นจะรับผิดชอบช่วยเหลือ', 1)
) as v(kind, title, description, ord)
where not exists (select 1 from public.fund_items where kind in ('PURPOSE', 'CONDITION'));

-- ตรวจผล
select kind, title, description from public.fund_items where kind in ('PURPOSE', 'CONDITION') order by kind, sort_order, id;
