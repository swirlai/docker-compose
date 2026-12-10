#!/bin/bash
# Runs in the swirl-init container before SWIRL starts: checks that a new
# installation has its own SECRET_KEY, then runs the database migrations.
#
# DS-5790: scripts/swirl-service.sh and scripts/install.sh write a generated
# SECRET_KEY into .env, but "docker compose up -d" does not go through them.
# Without a SECRET_KEY in .env, SWIRL runs on the key built into the image,
# which is the same in every copy of SWIRL. A new installation is stopped here
# until it has one. A database that already holds SWIRL's tables passes: giving
# a running deployment a new key signs everyone out, so that stays the
# operator's decision.
set -u

if [ -z "${SECRET_KEY:-}" ]; then
  # An empty SECRET_KEY="" in .env must not get in the way of reading the
  # settings for this look at the database.
  state="$(env -u SECRET_KEY python - <<'PY' 2>/dev/null | grep '^swirl-init-db=' | tail -1
import os
import time

os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'swirl_server.settings')
state = 'unknown'
try:
    from django.db import connection
    for _ in range(30):
        try:
            names = connection.introspection.table_names()
            state = 'existing' if 'django_migrations' in names else 'empty'
            break
        except Exception:
            connection.close()
            time.sleep(2)
except Exception:
    pass
print('swirl-init-db=' + state)
PY
)"
  case "${state#swirl-init-db=}" in
    empty)
      {
        echo "ERROR: this is a new installation and .env has no SECRET_KEY."
        echo "SWIRL was not started. Give the deployment its own key, then start it again:"
        echo "    echo \"SECRET_KEY=\\\"\$(openssl rand -hex 32)\\\"\" >> .env"
        echo "    docker compose up -d"
        echo "Without one, SWIRL would run on the key built into the image, which is the"
        echo "same in every copy of SWIRL. See SECRET_KEY in env.example."
      } >&2
      exit 1
      ;;
    existing)
      echo "WARNING: .env has no SECRET_KEY, so SWIRL runs on the key built into the image, which is the same in every copy of SWIRL. The database already holds a SWIRL installation, so the start goes on: setting a key signs everyone out once. See SECRET_KEY in env.example." >&2
      ;;
    *)
      echo "WARNING: .env has no SECRET_KEY, and the database could not be read to see whether this is a new installation. See SECRET_KEY in env.example." >&2
      ;;
  esac
fi

# Lets a test run the check alone.
[ "${SWIRL_INIT_CHECK_ONLY:-}" = "1" ] && exit 0

exec python swirl.py migrate -v
