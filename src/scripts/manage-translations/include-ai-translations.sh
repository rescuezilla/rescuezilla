#!/bin/bash
#
# Prepares a *copy* of the translation files, so that the build includes the
# AI-drafted translations.
#
# In a PO file, an AI draft is marked "fuzzy", so that Weblate lists it as
# "Needs editing" until a person has reviewed it. But msgfmt leaves out fuzzy
# entries. So remove the mark from the entries which have the comment line below.
# Other fuzzy entries (eg, human translations which are out of date) are not
# touched, and stay left out.
#
# Usage: include-ai-translations.sh DIRECTORY
#   DIRECTORY: modified in place, so never use the source tree itself

set -o errexit -o nounset -o pipefail

AI_COMMENT="# AI draft, not reviewed by a person yet"

find "$1" -name "*.po" -exec \
    sed --in-place "/^$AI_COMMENT\$/{n;/^#, fuzzy\$/d}" {} +
