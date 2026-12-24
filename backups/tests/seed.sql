-- Fictional data for the restore test. Deterministic: no random values, no clock.
CREATE TABLE customers (
  id integer PRIMARY KEY,
  name text NOT NULL,
  email text NOT NULL UNIQUE,
  phone text NOT NULL,
  address text NOT NULL
);

CREATE TABLE jobs (
  id integer PRIMARY KEY,
  customer_id integer NOT NULL REFERENCES customers (id),
  service text NOT NULL,
  status text NOT NULL,
  price_cents integer NOT NULL,
  scheduled_on date NOT NULL
);

INSERT INTO customers
  VALUES (1, 'Marion Quillby', 'marion.quillby@example.com', '555-0100', '1 Harbor Lane, Northbay');

INSERT INTO customers
SELECT n,
       first || ' ' || last,
       lower(first || '.' || last) || '.' || n || '@example.com',
       '555-01' || lpad((n % 100)::text, 2, '0'),
       n || ' ' || street || ', Northbay'
FROM (
  SELECT n,
         (ARRAY['Ada', 'Bram', 'Cleo', 'Dario', 'Elin', 'Fenn', 'Greta', 'Hollis'])[1 + n % 8] AS first,
         (ARRAY['Ashcombe', 'Brindlow', 'Carrowell', 'Dunmarsh', 'Elderfen', 'Foxleigh', 'Garnet'])[1 + n % 7] AS last,
         (ARRAY['Harbor Lane', 'Juniper Street', 'Lantern Road', 'Millpond Way', 'Orchard Rise'])[1 + n % 5] AS street
  FROM generate_series(2, 80) AS n
) AS people;

INSERT INTO jobs
SELECT n,
       1 + (n * 7) % 80,
       (ARRAY['plumbing', 'electrical', 'cleaning', 'appliance repair'])[1 + n % 4],
       (ARRAY['requested', 'scheduled', 'done', 'cancelled'])[1 + (n / 4) % 4],
       4500 + (n * 275) % 30000,
       DATE '2026-01-05' + n
FROM generate_series(1, 130) AS n;
