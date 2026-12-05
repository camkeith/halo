#include "../../../SQLCipher/include/halo_sqlite3.h"

#ifndef SQLITE_HAS_CODEC
#error "GRDBSQLite included a sqlite3.h without SQLITE_HAS_CODEC"
#endif

void halo_grdbsqlite_anchor(void) {}
