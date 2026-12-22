-- The servers the owner connected to Ask, and the tools each one offers (add-agent-tools D11, D12). These are
-- settings, not library items: nothing here is journaled. Tokens, sign-ins and the variables of a program are in the
-- login keychain and never here.
CREATE TABLE mcp_server (
  id TEXT PRIMARY KEY NOT NULL,
  name TEXT NOT NULL CONSTRAINT mcp_server_name CHECK (name <> ''),
  kind TEXT NOT NULL CONSTRAINT mcp_server_kind CHECK (kind IN ('http','program')),
  address TEXT NOT NULL CONSTRAINT mcp_server_address CHECK (address <> ''),
  arguments TEXT NOT NULL DEFAULT '[]' CONSTRAINT mcp_server_arguments CHECK (json_valid(arguments)),
  created_at TEXT NOT NULL,
  connected_at TEXT
) STRICT;

-- `digest` is the SHA-256 of the name, the description and the schema the owner saw. `changed` is set when the server
-- sends others, and only the owner's own choice clears it. A tool the server no longer lists stays as `absent`, without
-- its words, so that it cannot come back without its choice and its mark.
CREATE TABLE mcp_tool (
  server_id TEXT NOT NULL REFERENCES mcp_server(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT NOT NULL,
  schema TEXT NOT NULL,
  digest TEXT NOT NULL,
  choice TEXT NOT NULL DEFAULT 'chat' CONSTRAINT mcp_tool_choice CHECK (choice IN ('off','every','chat','always')),
  changed INTEGER NOT NULL DEFAULT 0 CONSTRAINT mcp_tool_changed CHECK (changed IN (0,1)),
  absent INTEGER NOT NULL DEFAULT 0 CONSTRAINT mcp_tool_absent CHECK (absent IN (0,1)),
  PRIMARY KEY (server_id, name)
) STRICT;
