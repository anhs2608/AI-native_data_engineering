

CREATE SCHEMA IF NOT EXISTS core;

-- Chạy lại từ đầu: xoá bảng theo thứ tự con -> cha
DROP TABLE IF EXISTS core.payments    CASCADE;
DROP TABLE IF EXISTS core.order_items CASCADE;
DROP TABLE IF EXISTS core.orders      CASCADE;
DROP TABLE IF EXISTS core.products    CASCADE;
DROP TABLE IF EXISTS core.customers   CASCADE;
DROP TABLE IF EXISTS core.categories  CASCADE;

-- ---------------------------------------------------------------------
-- 1. categories
-- ---------------------------------------------------------------------
CREATE TABLE core.categories (
    category_id    VARCHAR(6)   PRIMARY KEY
                   CHECK (category_id ~ '^CAT[0-9]{3}$'),
    category_name  VARCHAR(100) NOT NULL UNIQUE,
    -- audit columns
    source_system  VARCHAR(50)  NOT NULL DEFAULT 'api',
    ingested_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CHECK (updated_at >= created_at)
);

-- ---------------------------------------------------------------------
-- 2. customers  (BR1: customer_id duy nhất, email hợp lệ và không trùng)
-- ---------------------------------------------------------------------
CREATE TABLE core.customers (
    customer_id    VARCHAR(9)   PRIMARY KEY
                   CHECK (customer_id ~ '^CUS[0-9]{6}$'),
    full_name      VARCHAR(150) NOT NULL,
    email          VARCHAR(255) NOT NULL,
    phone          VARCHAR(20),
    city           VARCHAR(100),
    segment        VARCHAR(30),                 -- KPI: revenue by customer segment
    status         VARCHAR(10)  NOT NULL DEFAULT 'active'
                   CHECK (status IN ('active', 'inactive')),
    source_system  VARCHAR(50)  NOT NULL DEFAULT 'api',
    ingested_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT chk_customers_email_format
        CHECK (email ~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'),
    CHECK (updated_at >= created_at)
);
-- Email không trùng, không phân biệt hoa/thường (A@x.com = a@x.com)
CREATE UNIQUE INDEX uq_customers_email_lower ON core.customers (lower(email));

-- ---------------------------------------------------------------------
-- 3. products  (BR2: thuộc 1 category; giá bán, giá vốn không âm)
-- ---------------------------------------------------------------------
CREATE TABLE core.products (
    product_id     VARCHAR(9)    PRIMARY KEY
                   CHECK (product_id ~ '^PRD[0-9]{6}$'),
    category_id    VARCHAR(6)    NOT NULL
                   REFERENCES core.categories (category_id)
                   ON UPDATE CASCADE ON DELETE RESTRICT,
    product_name   VARCHAR(200)  NOT NULL,
    unit_price     NUMERIC(14,2) NOT NULL CHECK (unit_price >= 0),
    cost_price     NUMERIC(14,2) NOT NULL CHECK (cost_price >= 0),
    status         VARCHAR(15)   NOT NULL DEFAULT 'active'
                   CHECK (status IN ('active', 'inactive', 'discontinued')),
    source_system  VARCHAR(50)   NOT NULL DEFAULT 'api',
    ingested_at    TIMESTAMPTZ   NOT NULL DEFAULT now(),
    created_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    CHECK (updated_at >= created_at)
);

-- ---------------------------------------------------------------------
-- 4. orders  (BR3: thuộc đúng 1 customer; BR5: trạng thái)
-- ---------------------------------------------------------------------
CREATE TABLE core.orders (
    order_id       VARCHAR(9)   PRIMARY KEY
                   CHECK (order_id ~ '^ORD[0-9]{6}$'),
    customer_id    VARCHAR(9)   NOT NULL
                   REFERENCES core.customers (customer_id)
                   ON UPDATE CASCADE ON DELETE RESTRICT,
    order_date     TIMESTAMPTZ  NOT NULL,
    status         VARCHAR(10)  NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending', 'confirmed', 'shipped',
                                     'completed', 'cancelled')),
    channel        VARCHAR(15)  NOT NULL
                   CHECK (channel IN ('web', 'mobile_app', 'social')),
    source_system  VARCHAR(50)  NOT NULL DEFAULT 'api',
    ingested_at    TIMESTAMPTZ  NOT NULL DEFAULT now(),
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CHECK (updated_at >= created_at)
);

-- ---------------------------------------------------------------------
-- 5. order_items  (BR4: quantity > 0; 0 <= discount <= gross amount)
-- ---------------------------------------------------------------------
CREATE TABLE core.order_items (
    order_item_id   VARCHAR(11)   PRIMARY KEY
                    CHECK (order_item_id ~ '^ITM[0-9]{8}$'),
    order_id        VARCHAR(9)    NOT NULL
                    REFERENCES core.orders (order_id)
                    ON UPDATE CASCADE ON DELETE CASCADE,
    product_id      VARCHAR(9)    NOT NULL
                    REFERENCES core.products (product_id)
                    ON UPDATE CASCADE ON DELETE RESTRICT,
    quantity        INTEGER       NOT NULL CHECK (quantity > 0),
    unit_price      NUMERIC(14,2) NOT NULL CHECK (unit_price >= 0), -- giá tại thời điểm mua
    discount_amount NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (discount_amount >= 0),
    -- gross / net tự tính, không lưu lệch được
    gross_amount    NUMERIC(14,2) GENERATED ALWAYS AS (quantity * unit_price) STORED,
    net_amount      NUMERIC(14,2) GENERATED ALWAYS AS (quantity * unit_price - discount_amount) STORED,
    source_system   VARCHAR(50)   NOT NULL DEFAULT 'api',
    ingested_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    created_at      TIMESTAMPTZ   NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ   NOT NULL DEFAULT now(),
    CONSTRAINT chk_order_items_discount_le_gross
        CHECK (discount_amount <= quantity * unit_price),
    CHECK (updated_at >= created_at)
);

-- ---------------------------------------------------------------------
-- 6. payments  (BR6: trạng thái; BR7: order tồn tại, payment_date >= order_date)
-- ---------------------------------------------------------------------
CREATE TABLE core.payments (
    payment_id     VARCHAR(9)    PRIMARY KEY
                   CHECK (payment_id ~ '^PAY[0-9]{6}$'),
    order_id       VARCHAR(9)    NOT NULL
                   REFERENCES core.orders (order_id)
                   ON UPDATE CASCADE ON DELETE RESTRICT,
    payment_date   TIMESTAMPTZ   NOT NULL,
    amount         NUMERIC(14,2) NOT NULL CHECK (amount >= 0),
    payment_method VARCHAR(15)   NOT NULL
                   CHECK (payment_method IN ('cash', 'bank_transfer', 'card', 'e_wallet')),
    status         VARCHAR(10)   NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending', 'success', 'failed', 'refunded')),
    source_system  VARCHAR(50)   NOT NULL DEFAULT 'api',
    ingested_at    TIMESTAMPTZ   NOT NULL DEFAULT now(),
    created_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    updated_at     TIMESTAMPTZ   NOT NULL DEFAULT now(),
    CHECK (updated_at >= created_at)
);

-- BR7: payment_date >= order_date nằm ở 2 bảng khác nhau nên CHECK không làm được
-- -> dùng trigger kiểm tra khi INSERT/UPDATE payment.
CREATE OR REPLACE FUNCTION core.fn_check_payment_date()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_date TIMESTAMPTZ;
BEGIN
    SELECT order_date INTO v_order_date
    FROM core.orders
    WHERE order_id = NEW.order_id;

    IF v_order_date IS NOT NULL AND NEW.payment_date < v_order_date THEN
        RAISE EXCEPTION 'payment_date (%) phải >= order_date (%) của order %',
            NEW.payment_date, v_order_date, NEW.order_id
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_payments_check_date
BEFORE INSERT OR UPDATE OF payment_date, order_id ON core.payments
FOR EACH ROW EXECUTE FUNCTION core.fn_check_payment_date();

-- ---------------------------------------------------------------------
-- 7. Indexes
-- PostgreSQL tự tạo index cho PK và UNIQUE, nhưng KHÔNG tự tạo cho FK.
-- ---------------------------------------------------------------------
-- Index cho cột FK (join + tránh khoá toàn bảng khi xoá/cập nhật bảng cha)
CREATE INDEX idx_products_category_id   ON core.products    (category_id);
CREATE INDEX idx_orders_customer_id     ON core.orders      (customer_id);
CREATE INDEX idx_order_items_order_id   ON core.order_items (order_id);
CREATE INDEX idx_order_items_product_id ON core.order_items (product_id);
CREATE INDEX idx_payments_order_id      ON core.payments    (order_id);

-- Index phục vụ KPI theo thời gian / trạng thái
CREATE INDEX idx_orders_order_date      ON core.orders   (order_date);
CREATE INDEX idx_orders_status_date     ON core.orders   (status, order_date);
CREATE INDEX idx_payments_status        ON core.payments (status);

-- BR8: nạp incremental theo updated_at
CREATE INDEX idx_customers_updated_at   ON core.customers   (updated_at);
CREATE INDEX idx_products_updated_at    ON core.products    (updated_at);
CREATE INDEX idx_orders_updated_at      ON core.orders      (updated_at);
CREATE INDEX idx_order_items_updated_at ON core.order_items (updated_at);
CREATE INDEX idx_payments_updated_at    ON core.payments    (updated_at);


-- =====================================================================
-- 8. VERIFICATION QUERIES  (chụp kết quả làm bằng chứng)
-- =====================================================================

-- 8.1 Có đúng 6 bảng trong schema core  -> kỳ vọng: 6
SELECT COUNT(*) AS table_count
FROM information_schema.tables
WHERE table_schema = 'core' AND table_type = 'BASE TABLE';

SELECT table_name
FROM information_schema.tables
WHERE table_schema = 'core' AND table_type = 'BASE TABLE'
ORDER BY table_name;

-- 8.2 Quan hệ FK  -> kỳ vọng: 5 dòng
SELECT
    tc.table_name        AS child_table,
    kcu.column_name      AS child_column,
    ccu.table_name       AS parent_table,
    ccu.column_name      AS parent_column,
    tc.constraint_name
FROM information_schema.table_constraints tc
JOIN information_schema.key_column_usage kcu
  ON tc.constraint_name = kcu.constraint_name
 AND tc.table_schema   = kcu.table_schema
JOIN information_schema.constraint_column_usage ccu
  ON tc.constraint_name = ccu.constraint_name
 AND tc.table_schema   = ccu.table_schema
WHERE tc.table_schema = 'core'
  AND tc.constraint_type = 'FOREIGN KEY'
ORDER BY child_table, child_column;

-- 8.3 Tổng hợp constraint theo bảng (PK / FK / UNIQUE / CHECK)
SELECT conrelid::regclass AS table_name,
       CASE contype WHEN 'p' THEN 'PRIMARY KEY' WHEN 'f' THEN 'FOREIGN KEY'
                    WHEN 'u' THEN 'UNIQUE'      WHEN 'c' THEN 'CHECK' END AS type,
       COUNT(*) AS n
FROM pg_constraint
WHERE connamespace = 'core'::regnamespace
GROUP BY 1, 2
ORDER BY 1, 2;

-- 8.4 Danh sách index
SELECT tablename, indexname
FROM pg_indexes
WHERE schemaname = 'core'
ORDER BY tablename, indexname;

-- 8.5 Bản ghi sai bị constraint từ chối.
-- Mỗi test chạy trong 1 khối riêng, bắt lỗi và in NOTICE "PASS" nếu bị từ chối.
-- Không để lại dữ liệu trong bảng (dữ liệu tạm được xoá ở cuối).
DO $$
BEGIN
    -- dữ liệu hợp lệ tạm để test
    INSERT INTO core.categories (category_id, category_name) VALUES ('CAT999', 'Test category');
    INSERT INTO core.customers (customer_id, full_name, email)
        VALUES ('CUS999999', 'Test User', 'test@example.com');
    INSERT INTO core.products (product_id, category_id, product_name, unit_price, cost_price)
        VALUES ('PRD999999', 'CAT999', 'Test product', 100000, 60000);
    INSERT INTO core.orders (order_id, customer_id, order_date, status, channel)
        VALUES ('ORD999999', 'CUS999999', '2026-01-10 10:00:00+07', 'completed', 'web');

    -- T1: quantity = 0
    BEGIN
        INSERT INTO core.order_items (order_item_id, order_id, product_id, quantity, unit_price)
            VALUES ('ITM99999999', 'ORD999999', 'PRD999999', 0, 100000);
        RAISE NOTICE 'FAIL T1: quantity = 0 vẫn insert được';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS T1: quantity = 0 bị từ chối (%)', SQLERRM;
    END;

    -- T2: discount > gross amount
    BEGIN
        INSERT INTO core.order_items (order_item_id, order_id, product_id, quantity, unit_price, discount_amount)
            VALUES ('ITM99999998', 'ORD999999', 'PRD999999', 1, 100000, 150000);
        RAISE NOTICE 'FAIL T2';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS T2: discount > gross bị từ chối (%)', SQLERRM;
    END;

    -- T3: order trỏ tới customer không tồn tại
    BEGIN
        INSERT INTO core.orders (order_id, customer_id, order_date, channel)
            VALUES ('ORD999998', 'CUS000000', now(), 'web');
        RAISE NOTICE 'FAIL T3';
    EXCEPTION WHEN foreign_key_violation THEN
        RAISE NOTICE 'PASS T3: FK customer không tồn tại bị từ chối (%)', SQLERRM;
    END;

    -- T4: email trùng (khác hoa/thường)
    BEGIN
        INSERT INTO core.customers (customer_id, full_name, email)
            VALUES ('CUS999998', 'Dup User', 'TEST@example.com');
        RAISE NOTICE 'FAIL T4';
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'PASS T4: email trùng bị từ chối (%)', SQLERRM;
    END;

    -- T5: order status ngoài enum
    BEGIN
        INSERT INTO core.orders (order_id, customer_id, order_date, status, channel)
            VALUES ('ORD999997', 'CUS999999', now(), 'delivered', 'web');
        RAISE NOTICE 'FAIL T5';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS T5: status ''delivered'' bị từ chối (%)', SQLERRM;
    END;

    -- T6: payment_date < order_date
    BEGIN
        INSERT INTO core.payments (payment_id, order_id, payment_date, amount, payment_method, status)
            VALUES ('PAY999999', 'ORD999999', '2026-01-09 10:00:00+07', 100000, 'card', 'success');
        RAISE NOTICE 'FAIL T6';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS T6: payment_date < order_date bị từ chối (%)', SQLERRM;
    END;

    -- T7: giá âm
    BEGIN
        INSERT INTO core.products (product_id, category_id, product_name, unit_price, cost_price)
            VALUES ('PRD999998', 'CAT999', 'Bad price', -1, 0);
        RAISE NOTICE 'FAIL T7';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS T7: unit_price âm bị từ chối (%)', SQLERRM;
    END;

    -- T8: ID sai format
    BEGIN
        INSERT INTO core.categories (category_id, category_name) VALUES ('C1', 'Bad id');
        RAISE NOTICE 'FAIL T8';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'PASS T8: category_id sai format bị từ chối (%)', SQLERRM;
    END;

    -- dọn dữ liệu tạm
    DELETE FROM core.orders     WHERE order_id    = 'ORD999999';
    DELETE FROM core.products   WHERE product_id  = 'PRD999999';
    DELETE FROM core.customers  WHERE customer_id = 'CUS999999';
    DELETE FROM core.categories WHERE category_id = 'CAT999';
END;
$$;

-- 8.6 Bảng vẫn rỗng sau khi test (Lab 1 không nạp seed)  -> kỳ vọng: toàn 0
SELECT 'categories' AS t, COUNT(*) FROM core.categories
UNION ALL SELECT 'customers',   COUNT(*) FROM core.customers
UNION ALL SELECT 'products',    COUNT(*) FROM core.products
UNION ALL SELECT 'orders',      COUNT(*) FROM core.orders
UNION ALL SELECT 'order_items', COUNT(*) FROM core.order_items
UNION ALL SELECT 'payments',    COUNT(*) FROM core.payments;