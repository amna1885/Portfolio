#!/usr/bin/env bash
#
# Create 23 custom fields on a ClickUp list via the REST API.
#   - 19 base fields, then 4 formula fields that reference the returned IDs.
#
# Requirements: bash, curl, jq
# Token: set CLICKUP_TOKEN env var, or place it in ~/.clickup_token
#
# Usage:
#   export CLICKUP_TOKEN=pk_xxx        # (or: echo pk_xxx > ~/.clickup_token)
#   ./create_clickup_fields.sh
#
set -euo pipefail

LIST_ID="901416818123"
BASE="https://api.clickup.com/api/v2"

TOKEN="${CLICKUP_TOKEN:-}"
if [[ -z "$TOKEN" && -f "$HOME/.clickup_token" ]]; then
  TOKEN="$(cat "$HOME/.clickup_token")"
fi
if [[ -z "$TOKEN" ]]; then
  echo "ERROR: no token. Set CLICKUP_TOKEN or write it to ~/.clickup_token" >&2
  exit 1
fi

command -v jq >/dev/null || { echo "ERROR: jq is required" >&2; exit 1; }

# id_of[name] -> field id, populated as we create fields
declare -A id_of

# create_field "Field Name" '<json body>'
create_field() {
  local name="$1" body="$2" resp id
  resp="$(curl -s -X POST "$BASE/list/$LIST_ID/field" \
    -H "Authorization: $TOKEN" \
    -H "Content-Type: application/json" \
    -d "$body")"
  id="$(printf '%s' "$resp" | jq -r '.field.id // .id // empty')"
  if [[ -z "$id" ]]; then
    echo "FAILED: $name -> $resp" >&2
    return 1
  fi
  id_of["$name"]="$id"
  printf '%-30s %s\n' "$name" "$id"
}

# --- helpers to build payloads ---------------------------------------------
dropdown_body() { # name, then option names as args
  local name="$1"; shift
  local opts; opts="$(printf '%s\n' "$@" | jq -R . | jq -s 'to_entries | map({name: .value, orderindex: .key})')"
  jq -n --arg n "$name" --argjson o "$opts" \
    '{name:$n, type:"drop_down", type_config:{options:$o}}'
}
currency_body() { # name (USD => "$" prefix, 2 decimal precision)
  jq -n --arg n "$1" '{name:$n, type:"currency", type_config:{currency_type:"USD", precision:2}}'
}
number_body()     { jq -n --arg n "$1" '{name:$n, type:"number",     type_config:{}}'; }
checkbox_body()   { jq -n --arg n "$1" '{name:$n, type:"checkbox",   type_config:{}}'; }
short_text_body() { jq -n --arg n "$1" '{name:$n, type:"short_text", type_config:{}}'; }  # single-line "text"
long_text_body()  { jq -n --arg n "$1" '{name:$n, type:"text",       type_config:{}}'; }  # multi-line "long_text"

echo "=== Creating 19 base fields ==="

create_field "Trade" "$(dropdown_body "Trade" \
  "Site Work" "Concrete and Masonry" "Framing and Carpentry" "Window and Door" "Roofing" \
  "Plumbing" "HVAC" "Electrical" "Exterior Finishes" "Insulation" "Drywall" \
  "Interior Trim" "Paint" "Flooring and Tile" "Landscaping")"

create_field "Stage" "$(dropdown_body "Stage" "General" "Rough" "Final")"

create_field "Subcontractor Name" "$(short_text_body "Subcontractor Name")"

create_field "Contract Type" "$(dropdown_body "Contract Type" "Fixed Price" "Time and Material" "Cost Plus")"

create_field "Budgeted Amount"          "$(currency_body "Budgeted Amount")"
create_field "Original Contract Amount" "$(currency_body "Original Contract Amount")"
create_field "Total Change Orders"      "$(currency_body "Total Change Orders")"
create_field "Amount Paid to Date"      "$(currency_body "Amount Paid to Date")"

create_field "Payment Status" "$(dropdown_body "Payment Status" \
  "Not Started" "Deposit Paid" "Partial" "Paid in Full" "Disputed" "On Hold")"

create_field "Variance Reason" "$(dropdown_body "Variance Reason" \
  "On Budget" "Change Order" "Bad Estimate" "Scope Creep" "Delay Cost" \
  "Material Price Increase" "Sub Overcharge" "Other")"

create_field "Inspection Required" "$(checkbox_body "Inspection Required")"

create_field "Inspection Status" "$(dropdown_body "Inspection Status" \
  "Not Scheduled" "Scheduled" "Passed" "Failed" "Reinspection Needed")"

create_field "CO Amount" "$(currency_body "CO Amount")"
create_field "CO Reason" "$(long_text_body "CO Reason")"

create_field "CO Approval Status" "$(dropdown_body "CO Approval Status" \
  "Pending CEO Approval" "Approved" "Rejected")"

create_field "Number of Workers"            "$(number_body "Number of Workers")"
create_field "Hours on Site"                "$(number_body "Hours on Site")"
create_field "Percent Complete This Trade"  "$(number_body "Percent Complete This Trade")"
create_field "Crew Lead Name"               "$(short_text_body "Crew Lead Name")"

echo
echo "=== Creating 4 formula fields ==="

# Formula field payload. ClickUp expresses formulas in type_config.formula,
# referencing other fields by {ID}. (Formula creation via API is not officially
# documented; if the API rejects these, create them in the UI using the same
# expressions shown below.)
formula_body() { # name, formula-expression
  jq -n --arg n "$1" --arg f "$2" '{name:$n, type:"formula", type_config:{formula:$f}}'
}

OCA="${id_of["Original Contract Amount"]}"
TCO="${id_of["Total Change Orders"]}"
APD="${id_of["Amount Paid to Date"]}"
BUD="${id_of["Budgeted Amount"]}"
NOW="${id_of["Number of Workers"]}"
HOS="${id_of["Hours on Site"]}"

create_field "Revised Contract Amount" "$(formula_body "Revised Contract Amount" "{$OCA} + {$TCO}")" || true
RCA="${id_of["Revised Contract Amount"]:-}"

# Amount Remaining & Variance to Budget depend on Revised Contract Amount.
# If the API created RCA, reference it; otherwise fall back to (OCA+TCO) inline.
if [[ -n "$RCA" ]]; then
  REVREF="{$RCA}"
else
  REVREF="({$OCA} + {$TCO})"
fi

create_field "Amount Remaining"   "$(formula_body "Amount Remaining"   "$REVREF - {$APD}")" || true
create_field "Variance to Budget" "$(formula_body "Variance to Budget" "$REVREF - {$BUD}")" || true
create_field "Total Man-Hours"    "$(formula_body "Total Man-Hours"    "{$NOW} * {$HOS}")"  || true

echo
echo "=== All field names and IDs ==="
for n in \
  "Trade" "Stage" "Subcontractor Name" "Contract Type" "Budgeted Amount" \
  "Original Contract Amount" "Total Change Orders" "Amount Paid to Date" \
  "Payment Status" "Variance Reason" "Inspection Required" "Inspection Status" \
  "CO Amount" "CO Reason" "CO Approval Status" "Number of Workers" "Hours on Site" \
  "Percent Complete This Trade" "Crew Lead Name" "Revised Contract Amount" \
  "Amount Remaining" "Variance to Budget" "Total Man-Hours"; do
  printf '%-30s %s\n' "$n" "${id_of["$n"]:-(not created)}"
done
