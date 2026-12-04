#!/usr/bin/env bash
#
# check-portal-chat.sh - why is there no chat button on the patient portal?
#
#   scripts/check-portal-chat.sh <org alias>
#
# Read-only. It changes nothing in the org. It checks, in the order the chat
# needs them, the pieces of docs/INSTALL.md step 10 that Salesforce keeps out
# of metadata, and then asks the messaging server for the deployment's
# configuration the same way the portal's chat script does, from the portal's
# origin. That last answer settles the two causes a missing button most often
# has: the deployment is not published, or the portal is not on the CORS list.
#
# Each line says OK, MISSING (with the fix) or "could not check". The exit
# code is 1 when anything is MISSING, so it can be scripted.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/check-portal-chat.sh <org alias>"
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."
need curl "It asks the messaging server for the chat's configuration."

DEPLOYMENT=Patient_Portal_Chat
AGENT=Patient_Portal_Agent
CERT=Patient_Portal_Chat
missing=0

ok()      { printf '  OK       %s\n' "$*"; }
miss()    { printf '  MISSING  %s\n' "$*"; missing=1; }
unknown() { printf '  ?        could not check: %s\n' "$*"; }

query() {   # query <SOQL> [--use-tooling-api]: the records as JSON, or "error"
  local out
  if out=$(sf data query --target-org "$ORG" --json --query "$1" ${2:+"$2"} 2>/dev/null) \
     && jq -e '.result.records' > /dev/null 2>&1 <<< "$out"; then
    jq -c '.result.records' <<< "$out"
  else
    echo error
  fi
}

step "Patient portal chat in $ORG (read-only)"

org_json=$(sf org display --target-org "$ORG" --json 2>/dev/null) \
  || die "Could not reach $ORG. Sign in first: sf org login web --alias $ORG"
org_id=$(jq -r '.result.id // empty' <<< "$org_json" | cut -c1-15)
instance=$(jq -r '.result.instanceUrl // empty' <<< "$org_json")
instance="${instance%/}"

# 1. The chat site URL the portal loads the chat script from (step 10.3).
settings=$(query "SELECT Chat_Site_Url__c, Scrt_Url__c, Deployment_Name__c FROM Patient_Portal_Setting__mdt WHERE DeveloperName = 'Default'")
site_url=""
scrt=""
if [ "$settings" = error ]; then
  unknown "Patient_Portal_Setting__mdt.Default (is the Salesforce deploy done? docs/INSTALL.md, step 6)"
else
  site_url=$(jq -r '.[0].Chat_Site_Url__c // empty' <<< "$settings")
  site_url="${site_url%/}"
  scrt=$(jq -r '.[0].Scrt_Url__c // empty' <<< "$settings")
  name=$(jq -r '.[0].Deployment_Name__c // empty' <<< "$settings")
  [ -n "$name" ] && DEPLOYMENT="$name"
  if [ -n "$site_url" ]; then
    ok "chat site URL: $site_url"
  else
    miss "chat site URL. Copy the ESW site's URL from Digital Experiences -> All Sites, then: scripts/set-portal-chat-url.sh $ORG '<URL with ESW>' (step 10.3)"
  fi
fi
[ -n "$scrt" ] || scrt="${instance/.my.salesforce.com/.my.salesforce-scrt.com}"
scrt="${scrt%/}"

# The portal and the chat site share the org's my.site.com host.
origin=""
[ -n "$site_url" ] && origin=$(sed -E 's#^(https://[^/]+).*#\1#' <<< "$site_url")

# 1b. The URL must be the deployment's own ESW site. A failed wizard Save
#     leaves extra ESW_... sites; one of those loads the chat script but
#     refuses to be framed, so no button shows (docs/TROUBLESHOOTING.md, Dec 2).
if [ -n "$site_url" ]; then
  prefix="${site_url#https://*/}"
  [ "$prefix" = "$site_url" ] && prefix=""
  own=""
  configs=$(query "SELECT Site FROM EmbeddedServiceConfig WHERE DeveloperName = '$DEPLOYMENT'" --use-tooling-api)
  [ "$configs" != error ] && own=$(jq -r '.[0].Site // empty' <<< "$configs")
  sites=$(query "SELECT Name, UrlPathPrefix FROM Site WHERE UrlPathPrefix LIKE 'ESW%'")
  # Each ESW site has a Visualforce twin at <prefix>vforcesite: the same
  # site, not a leftover, so it is not counted.
  [ "$sites" != error ] && sites=$(jq '[.[] | select(.UrlPathPrefix | endswith("vforcesite") | not)]' <<< "$sites")
  if [ -n "$own" ] && [ "$sites" != error ]; then
    own_prefix=$(jq -r --arg n "$own" '[.[] | select(.Name == $n)][0].UrlPathPrefix // empty' <<< "$sites")
    if [ -z "$own_prefix" ]; then
      unknown "the URL path of the deployment's site $own"
    elif [ "$own_prefix" = "$prefix" ]; then
      ok "the chat site URL is the deployment's own site ($own)"
    else
      miss "the deployment's own site: the URL points to /$prefix, but $DEPLOYMENT uses $own (/$own_prefix). Run: scripts/set-portal-chat-url.sh $ORG '$origin/$own_prefix'"
    fi
  elif [ "$sites" != error ]; then
    count=$(jq length <<< "$sites")
    if ! jq -e --arg p "$prefix" 'any(.[]; .UrlPathPrefix == $p)' > /dev/null <<< "$sites"; then
      miss "an ESW site at /$prefix: no such site. Copy the ESW site's URL from Digital Experiences -> All Sites, then run scripts/set-portal-chat-url.sh again"
    elif [ "$count" -gt 1 ]; then
      warn "$count ESW sites exist ($(jq -r '[.[].UrlPathPrefix] | join(", ")' <<< "$sites")). The chat site URL must be $DEPLOYMENT's own site (its Site Endpoint); the others are left over from failed saves."
    else
      ok "the chat site URL is the org's only ESW site"
    fi
  else
    unknown "which ESW site the deployment uses (compare the URL with its Site Endpoint)"
  fi
fi

# 1c. The site serves the chat script. A site that exists but was never
#     published answers 404 (or a login page) instead (docs/TROUBLESHOOTING.md, Dec 2).
if [ -n "$site_url" ]; then
  script_url="$site_url/assets/js/bootstrap.min.js"
  # -L: a new org's site answers 307 first (Dec 4); judge the final answer.
  got=$(curl -sSL -o /dev/null -w '%{http_code} %{content_type}' "$script_url" 2>/dev/null || echo "000 ")
  code="${got%% *}"
  kind="${got#* }"
  if [ "$code" = 000 ]; then
    unknown "the chat script at $script_url did not answer"
  elif [ "$code" = 200 ] && [[ "$kind" == *javascript* ]]; then
    ok "the chat site serves the chat script"
  else
    miss "the chat script: $script_url answered HTTP $code ${kind:-}. Publish the deployment (Setup -> Embedded Service Deployments -> $DEPLOYMENT -> Publish), wait a few minutes; if it still fails, All Sites -> its ESW site -> Builder -> Publish"
  fi
fi

# 1d. The chat site lets the portal frame it. Enhanced Chat draws its window
#     in a frame of the ESW site, and that site sends a frame-ancestors list
#     built from its own "Trusted Domains for Inline Frames". A new ESW site
#     lists only Salesforce's own domains, so the portal's frame is refused and
#     no button shows (docs/TROUBLESHOOTING.md, Dec 2).
if [ -n "$site_url" ] && [ -n "$origin" ]; then
  frame_headers=$(mktemp)
  fcode=$(curl -sS -o /dev/null -D "$frame_headers" -w '%{http_code}' "$site_url/" 2>/dev/null || echo 000)
  ancestors=$(tr -d '\r' < "$frame_headers" | awk -F': ' 'tolower($1) == "content-security-policy" {print $2}' \
              | tr ';' '\n' | sed -E 's/^ +//' | awk '$1 == "frame-ancestors"' | tail -1)
  rm -f "$frame_headers"
  host="${origin#https://}"
  if [ "$fcode" = 000 ] || [ "${fcode:0:1}" != 2 ]; then
    unknown "who may frame the chat site ($site_url/ answered HTTP $fcode)"
  elif [ -z "$ancestors" ]; then
    ok "the chat site can be framed by the portal"
  elif [[ " $ancestors " == *" $host "* || " $ancestors " == *" $origin "* || " $ancestors " == *" * "* || " $ancestors " == *" $origin/ "* ]]; then
    ok "the chat site can be framed by the portal ($host)"
  else
    miss "the portal's domain in the chat site's frame list: it allows only '${ancestors#frame-ancestors }'. Setup -> Sites -> the deployment's ESW site -> Trusted Domains for Inline Frames -> Add Domain -> $host, then Builder -> Publish"
  fi
fi

# 2. The certificate the portal signs the patient's token with (step 10.2).
certs=$(query "SELECT DeveloperName FROM Certificate WHERE DeveloperName = '$CERT'" --use-tooling-api)
if [ "$certs" = error ]; then unknown "certificate $CERT"
elif [ "$(jq length <<< "$certs")" != 0 ]; then ok "certificate $CERT"
else miss "certificate $CERT: Setup -> Certificate and Key Management -> Create Self-Signed Certificate (step 10.2)"
fi

# 3. The Messaging channel the deployment uses (step 10.1).
channels=$(query "SELECT Id FROM MessagingChannel WHERE DeveloperName = '$DEPLOYMENT'")
if [ "$channels" = error ]; then unknown "Messaging channel $DEPLOYMENT"
elif [ "$(jq length <<< "$channels")" != 0 ]; then ok "Messaging channel $DEPLOYMENT"
else miss "Messaging channel $DEPLOYMENT: Setup -> Messaging Settings -> New Channel -> Enhanced Chat (step 10.1)"
fi

# 4. The portal agent is active, or chats wait for a person (step 6 publishes it).
versions=$(query "SELECT Status FROM BotVersion WHERE BotDefinition.DeveloperName = '$AGENT'")
if [ "$versions" = error ]; then unknown "agent $AGENT"
elif jq -e 'any(.[]; .Status == "Active")' > /dev/null <<< "$versions"; then ok "agent $AGENT is active"
elif [ "$(jq length <<< "$versions")" != 0 ]; then miss "an active version of $AGENT: Setup -> Agentforce Agents -> $AGENT -> Activate"
else miss "agent $AGENT: run scripts/setup-portal-agent.sh $ORG"
fi

# 5. The portal's origin on the CORS list (Salesforce adds it; Detailed guide, step 10).
if [ -n "$origin" ]; then
  cors=$(query "SELECT UrlPattern FROM CorsWhitelistEntry")
  if [ "$cors" = error ]; then
    unknown "CORS list (Setup -> CORS should hold $origin)"
  elif jq -e --arg o "$origin" 'any(.[]; (.UrlPattern | rtrimstr("/")) == $o)' > /dev/null <<< "$cors"; then
    ok "CORS entry $origin"
  else
    miss "CORS entry $origin: Setup -> CORS -> New -> $origin, then publish the deployment again"
  fi
fi

# 6. What the chat script itself gets: the deployment's configuration, asked
#    from the portal's origin, as the browser does before it draws the button.
if [ -n "$org_id" ] && [ -n "$origin" ]; then
  url="$scrt/embeddedservice/v1/embedded-service-config?orgId=$org_id&esConfigName=$DEPLOYMENT&language=en_US"
  headers=$(mktemp)
  trap 'rm -f "$headers"' EXIT
  status=$(curl -sS -o /dev/null -D "$headers" -w '%{http_code}' -H "Origin: $origin" "$url" 2>/dev/null || echo 000)
  allowed=$(tr -d '\r' < "$headers" | awk -F': ' 'tolower($1) == "access-control-allow-origin" {print $2}' | tail -1)
  if [ "$status" = 000 ]; then
    unknown "the messaging server $scrt did not answer"
  elif [ "${status:0:1}" != 2 ]; then
    miss "a published deployment: the messaging server answered HTTP $status for $DEPLOYMENT. Setup -> Embedded Service Deployments -> $DEPLOYMENT -> Publish, wait a few minutes (step 10.1)"
  elif [ "$allowed" = "$origin" ] || [ "$allowed" = "*" ]; then
    ok "the deployment is published and answers the portal's origin"
  else
    miss "the messaging server answers, but not to $origin (CORS). Add it in Setup -> CORS, then publish the deployment again"
  fi
fi
endstep

if [ "$missing" = 1 ]; then
  echo
  echo "Fix what is MISSING, then reload the portal in a private window: the browser keeps a failed chat answer (docs/TROUBLESHOOTING.md, Patient portal)."
  exit 1
fi
echo
echo "Everything the chat needs is in place. If the button still does not show, reload in a private window and read the browser console (docs/TROUBLESHOOTING.md, Patient portal)."
