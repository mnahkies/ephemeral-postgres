MODULES = ensure_role_and_database_exists

PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
PG_CFLAGS += -Wno-declaration-after-statement

include $(PGXS)
