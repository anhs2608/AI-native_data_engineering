# Lab 1 — bài thực hành tiếp tục ở nhà

Đọc `docs/business_requirements.md` và `docs/data_contract.md`. Tự vẽ ERD
trên dbdiagram.io; lưu thiết kế thành `database/ecommerce_oltp.dbml`.

Mở Docker Desktop, chạy `docker compose up -d postgres`, kết nối DBeaver
với database `ecommerce` theo `.env.example`. Hoàn thiện
`sql/student/01_create_oltp.sql`: tạo schema `core`, 6 bảng theo data contract,
PK, FK, UNIQUE/CHECK và các index cần thiết. Chạy script và kiểm tra bằng SQL
rằng có đúng 6 bảng, quan hệ FK đúng và một bản ghi sai bị constraint từ chối.

Nộp ERD, SQL, bằng chứng kiểm tra, và commit Git. Giữ repo này cho Buổi 2.
Đáp án đối chiếu sẽ được phát trước Buổi 2.
