#!/bin/bash
# Compatibility shim for upstream Portal/AiKA tests and callers.
SHUNT_BACKEND="${SHUNT_BACKEND:-portal}"
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/shunt.sh"
