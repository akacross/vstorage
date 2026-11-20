#!/usr/bin/env bash
# Everything that can be checked without a game, for vstorage. Run from anywhere:
#
#   ./lib/vstorage/test/check.sh
#
# The logic lives in lib/akacross/test/check.sh so there is ONE copy of the
# native list and the audits to keep current. Only the per-mod facts live here.
#
# EXEMPT: declared in DEPENDENCIES but deliberately not bound to a local by the
# entry - either a load side effect (it publishes globals rather than being
# called by name) or listed only so a missing file is reported by name at
# startup, with the module require()d directly where it is used.
EXEMPT=' bit colors extra_funcs ffi moonloader ' \
TESTS='lib/vstorage/test/vstorage_test.lua lib/akacross/test/deps_foreign_test.lua' \
exec "$(dirname "$0")/../../akacross/test/check.sh" vstorage
