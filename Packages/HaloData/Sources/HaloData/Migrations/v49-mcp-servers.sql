-- The servers the owner connected to Ask, and the tools each one offers (add-agent-tools D11, D12). These are
-- settings, not library items: nothing here is journaled. Tokens, sign-ins and the variables of a program are in the
-- login keychain and never here.
CREATE TABLE mcp_server (
  id TEXT PRIMARY KEY NOT NULL,
  name TEXT NOT NULL CHECK (name <> ''),
  kind TEXT NOT NULL CHECK (kind IN ('http','program')),
  address TEXT NOT NULL CHECK (address <> ''),
  arguments TEXT NOT NULL DEFAULT '[]' CHECK (json_valid(arguments)),
  created_at TEXT NOT NULL,
  connected_at TEXT
) STRICT;

-- `digest` is the SHA-256 of the name, the description and the schema the owner saw. `changed` is set when the server
-- sends others, and only the owner's own choice clears it.
CREATE TABLE mcp_tool (
  server_id TEXT NOT NULL REFERENCES mcp_server(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT NOT NULL,
  schema TEXT NOT NULL,
  digest TEXT NOT NULL,
  choice TEXT NOT NULL DEFAULT 'chat' CHECK (choice IN ('off','every','chat','always')),
  changed INTEGER NOT NULL DEFAULT 0 CHECK (changed IN (0,1)),
  PRIMARY KEY (server_id, name)
) STRICT;
