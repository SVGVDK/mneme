-- Mneme: схема первой миграции.
-- Поиск читает только чанки активной версии документа.
-- Циклический внешний ключ documents -> document_versions не ставится:
-- active_version_id переключается транзакцией воркера после полного эмбеддинга.

CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE sources (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  kind       text NOT NULL CHECK (kind IN ('folder', 'upload')),
  uri        text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE documents (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  source_id         uuid NOT NULL REFERENCES sources (id) ON DELETE CASCADE,
  path              text NOT NULL,
  mime              text NOT NULL,
  title             text,
  byte_size         bigint,
  content_hash      text,
  status            text NOT NULL CHECK (
                      status IN ('pending', 'parsing', 'embedding', 'ready', 'failed')
                    ),
  error             text,
  active_version_id uuid,
  file_mtime        timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  UNIQUE (source_id, path)
);

CREATE INDEX documents_inflight_idx
  ON documents (status, updated_at)
  WHERE status <> 'ready';

CREATE TABLE document_versions (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_id   uuid NOT NULL REFERENCES documents (id) ON DELETE CASCADE,
  content_hash  text NOT NULL,
  parser        text NOT NULL CHECK (parser IN ('md', 'pdf')),
  extracted_text text NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  UNIQUE (document_id, content_hash)
);

CREATE TABLE chunks (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_id    uuid NOT NULL REFERENCES documents (id) ON DELETE CASCADE,
  version_id     uuid NOT NULL REFERENCES document_versions (id) ON DELETE CASCADE,
  ordinal        int  NOT NULL,
  heading_path   text NOT NULL DEFAULT '',
  body           text NOT NULL,
  token_estimate int  NOT NULL,
  tsv            tsvector GENERATED ALWAYS AS (
                   to_tsvector(
                     'russian',
                     coalesce(heading_path, '') || ' ' || body
                   )
                 ) STORED,
  UNIQUE (version_id, ordinal)
);

CREATE INDEX chunks_tsv_idx ON chunks USING gin (tsv);
CREATE INDEX chunks_version_idx ON chunks (version_id);
CREATE INDEX chunks_document_idx ON chunks (document_id);

-- 1024 — размерность bge-m3. Если выбранная модель отвечает другим размером,
-- колонку меняют до загрузки данных, а не после.
CREATE TABLE embeddings (
  chunk_id  uuid PRIMARY KEY REFERENCES chunks (id) ON DELETE CASCADE,
  model     text NOT NULL,
  embedding vector(1024) NOT NULL
);

CREATE INDEX embeddings_hnsw_idx
  ON embeddings
  USING hnsw (embedding vector_cosine_ops);

CREATE TABLE asks (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  question    text NOT NULL,
  answer      text,
  embed_ms    int,
  retrieve_ms int,
  generate_ms int,
  model       text,
  created_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE ask_hits (
  ask_id      uuid NOT NULL REFERENCES asks (id) ON DELETE CASCADE,
  chunk_id    uuid NOT NULL REFERENCES chunks (id),
  rank        int  NOT NULL,
  fts_rank    int,
  vector_rank int,
  rrf_score   double precision NOT NULL,
  PRIMARY KEY (ask_id, chunk_id)
);

-- Релевантность размечается по пути файла: чанки слишком дробные для ручной разметки.
CREATE TABLE eval_items (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  question       text NOT NULL,
  relevant_paths text[] NOT NULL,
  notes          text,
  created_at     timestamptz NOT NULL DEFAULT now()
);
