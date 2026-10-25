-- Explicit one-time deployment migration; startup never seeds or repairs state.
CREATE TABLE customers (
  id text PRIMARY KEY CHECK (length(id) BETWEEN 1 AND 64),
  name text NOT NULL CHECK (length(name) BETWEEN 1 AND 128),
  email text NOT NULL CHECK (length(email) BETWEEN 1 AND 320),
  image_url text NOT NULL CHECK (length(image_url) BETWEEN 1 AND 512)
);
CREATE TABLE invoices (
  id text PRIMARY KEY CHECK (length(id) BETWEEN 1 AND 64),
  customer_id text NOT NULL REFERENCES customers(id),
  amount integer NOT NULL CHECK (amount > 0),
  status text NOT NULL CHECK (status IN ('pending','paid')),
  date date NOT NULL
);
CREATE INDEX invoices_date_id ON invoices(date DESC,id DESC);
CREATE TABLE revenue (
  position integer PRIMARY KEY CHECK (position BETWEEN 1 AND 12),
  month text NOT NULL UNIQUE CHECK (length(month) BETWEEN 1 AND 12),
  revenue integer NOT NULL CHECK (revenue >= 0)
);
CREATE TABLE sessions (
  token_hash text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  csrf text NOT NULL CHECK (csrf ~ '^[0-9a-f]{64}$'), email text NOT NULL,
  expires_at timestamptz NOT NULL
);
