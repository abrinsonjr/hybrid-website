-- Inquiry form storage. Safe to run repeatedly (Ansible applies it on every run).

CREATE TABLE IF NOT EXISTS public.inquiries (
    id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    submission_id  uuid        NOT NULL UNIQUE,              -- set by the Worker; makes outbox retries safe
    received_at    timestamptz NOT NULL DEFAULT now(),
    name           text        NOT NULL CHECK (char_length(name)    BETWEEN 1 AND 200),
    email          text        NOT NULL CHECK (char_length(email)   BETWEEN 3 AND 320),
    service        text                 CHECK (char_length(service) <= 100),
    message        text        NOT NULL CHECK (char_length(message) BETWEEN 1 AND 5000),
    source_country text                 CHECK (char_length(source_country) <= 2),
    status         text        NOT NULL DEFAULT 'new'
                               CHECK (status IN ('new', 'contacted', 'qualified', 'closed', 'spam')),
    notes          text
);

CREATE INDEX IF NOT EXISTS inquiries_received_at_idx ON public.inquiries (received_at DESC);
CREATE INDEX IF NOT EXISTS inquiries_status_idx      ON public.inquiries (status);

-- Nobody gets anything by default
REVOKE ALL ON DATABASE inquiries FROM PUBLIC;
REVOKE ALL ON DATABASE nocodb FROM PUBLIC;   -- NocoDB's own database: only its owner (nocodb_app) connects
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON public.inquiries FROM PUBLIC;

-- The Worker (via Hyperdrive) can only add rows. The SELECT on submission_id
-- is what ON CONFLICT (submission_id) DO NOTHING needs; it can't read anything else.
GRANT CONNECT ON DATABASE inquiries TO inquiry_writer;
GRANT USAGE   ON SCHEMA public      TO inquiry_writer;
GRANT INSERT (submission_id, received_at, name, email, service, message, source_country)
      ON public.inquiries TO inquiry_writer;
GRANT SELECT (submission_id) ON public.inquiries TO inquiry_writer;

-- NocoDB: read, update status/notes, delete spam. No schema changes.
GRANT CONNECT ON DATABASE inquiries TO nocodb_app;
GRANT USAGE   ON SCHEMA public      TO nocodb_app;
GRANT SELECT, UPDATE, DELETE ON public.inquiries TO nocodb_app;
