-- Demo PostgreSQL schema and data for the generic Postgres table app.
CREATE SCHEMA IF NOT EXISTS nyx_demo;

CREATE TABLE IF NOT EXISTS nyx_demo.servers (
    id          SERIAL PRIMARY KEY,
    name        TEXT NOT NULL UNIQUE,
    environment TEXT NOT NULL,
    region      TEXT NOT NULL,
    cpu_cores   INTEGER NOT NULL,
    memory_gb   INTEGER NOT NULL,
    status      TEXT NOT NULL DEFAULT 'running',
    owner       TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Simple auto-updatable view in the public schema so the NYX pg_generic CRUD
-- endpoint (which always connects to the nyx database) can edit the demo rows.
CREATE OR REPLACE VIEW public.demo_servers AS
SELECT id, name, environment, region, cpu_cores, memory_gb, status, owner
FROM nyx_demo.servers;

INSERT INTO nyx_demo.servers (name, environment, region, cpu_cores, memory_gb, status, owner)
VALUES
    ('web-01',     'production', 'eu-west-3', 4,  8, 'running', 'ops'),
    ('web-02',     'production', 'eu-west-3', 4,  8, 'running', 'ops'),
    ('db-01',      'production', 'eu-west-3', 8, 32, 'running', 'dba'),
    ('staging-01', 'staging',    'eu-west-3', 2,  4, 'stopped', 'dev'),
    ('lab-01',     'lab',        'eu-west-3', 2,  4, 'running', 'lab')
ON CONFLICT (name) DO NOTHING;
