#!/usr/bin/env bash
#
# setup-sample-person.sh - the role and the sample accounts the patient
# portal, the devices and the use case scenarios use (docs/INSTALL-GUIDE.md, step 10, what step 6 already did):
#
#   0. The business Account "Cloud Architect 101": the organization's own
#      account, which the Internal Device (the corp ticket gauge) belongs to
#      (install step 12b). The Asset's Account field lists only business
#      accounts for an Internal Device and only Person Accounts for a
#      Monitoring Device (the lookup filter on Asset.AccountId).
#   1. Your user gets the role Care Team Administrator (the deploy ships it),
#      unless it already has a role. Salesforce enables a portal user only on
#      an account whose owner has a role ("portal account owner must have a
#      role"), and you own the sample account.
#   2. The sample Person Account, "Test Monitored Person", with your own plus
#      address (you+monitored-person@...) as its email.
#   3. Its portal login: a Customer Community user on that account. First it
#      turns on Digital Experiences > Settings > "Allow using standard external
#      profiles for self-registration, user creation, and login", which a new
#      org needs before it takes a user on that profile.
#   4. That user's permission sets: Patient_Portal_User (the site and its API)
#      and AWS_IoT_Relay_Callers (live readings on My monitor).
#
# It sends no email and sets no password: the login's password is set when a
# use case scenario first signs in to the portal (docs/TRY-IT.md, scenario 7).
#
#   scripts/setup-sample-person.sh <org alias>
#   SAMPLE_PERSON_EMAIL=you+someone@example.com scripts/setup-sample-person.sh <org alias>
#
# Safe to repeat: a role you hold is kept, and an account, user or assignment
# that exists is reused and never changed. Never fatal for what the org lacks:
# with Person Accounts off, no Customer Community licence, or a permission set
# not deployed yet, it says what to turn on (exit 0), and the next run of this
# script or scripts/install.sh finishes the job.

set -euo pipefail
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ORG="${1:-${SF_TARGET_ORG:-}}"
[ -n "$ORG" ] || die "Name the org: scripts/setup-sample-person.sh <org alias>"
need sf "Install the Salesforce CLI - see docs/INSTALL.md, step 1."
need jq "It reads the CLI's JSON output."

ROLE=Care_Team_Administrator
BUSINESS='Cloud Architect 101'
PROFILE='Customer Community User'
FIRST=Test
LAST='Monitored Person'
SETS=(Patient_Portal_User AWS_IoT_Relay_Callers)

query() {   # query <SOQL>: the records as JSON; stops when the org would not answer
  local out
  out=$(sf data query --target-org "$ORG" --json --query "$1" 2>/dev/null) \
    || die "Could not ask $ORG ($1). Is the alias right and are you signed in (sf org display --target-org $ORG)?"
  jq -c '.result.records // []' <<< "$out"
}
first() { jq -r ".[0].$1 // empty"; }   # first <field>: that field of the first record, or nothing

# A new org refuses users on the standard Customer Community User profile until
# Digital Experiences > Settings > "Allow using standard external profiles for
# self-registration, user creation, and login" is on. It is a Communities
# setting, so it is deployed here, just before the first portal user is made.
# Deploying it again changes nothing.
allow_standard_external_profiles() {
  local work
  work=$(mktemp -d)
  mkdir -p "$work/settings"
  cat > "$work/settings/Communities.settings" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<CommunitiesSettings xmlns="http://soap.sforce.com/2006/04/metadata">
    <enableOotbProfExtUserOpsEnable>true</enableOotbProfExtUserOpsEnable>
</CommunitiesSettings>
XML
  cat > "$work/package.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<Package xmlns="http://soap.sforce.com/2006/04/metadata">
    <types><members>Communities</members><name>Settings</name></types>
    <version>67.0</version>
</Package>
XML
  if sf project deploy start --metadata-dir "$work" --target-org "$ORG" --test-level NoTestRun --wait 10 > /dev/null 2>&1; then
    echo "  standard external profiles are allowed for user creation (Digital Experiences > Settings)"
  else
    warn "Could not turn on Allow using standard external profiles in $ORG; creating the login anyway."
  fi
  rm -rf "$work"
}

step "Your role, and the sample accounts"
display=$(sf org display --target-org "$ORG" --json 2>/dev/null) || die "Could not read $ORG: run sf org login web --alias $ORG."
me=$(jq -r '.result.username // empty' <<< "$display")
org_id=$(jq -r '.result.id // empty' <<< "$display")
[ -n "$me" ] && [ -n "$org_id" ] || die "Could not read your username and the org Id from $ORG."
mine=$(query "SELECT Id, UserRoleId, UserRole.Name, Email, TimeZoneSidKey, LocaleSidKey, EmailEncodingKey, LanguageLocaleKey FROM User WHERE Username = '$me'")
v() { first "$1" <<< "$mine"; }
my_id=$(v Id)

# 0. The business account, before anything that may stop early: it needs
# neither the role nor Person Accounts. With Person Accounts on, it takes a
# business record type, so it never lands on a Person Account default.
if [ -n "$(query "SELECT Id FROM Account WHERE Name = '$BUSINESS' LIMIT 1" | first Id)" ]; then
  echo "  the business account $BUSINESS exists"
else
  business_type=$(sf data query --target-org "$ORG" --json \
    --query "SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND IsPersonType = false AND IsActive = true ORDER BY CreatedDate LIMIT 1" 2>/dev/null \
    | jq -r '.result.records[0].Id // empty' 2>/dev/null || true)
  values="Name='$BUSINESS'"
  [ -z "$business_type" ] || values="RecordTypeId='$business_type' $values"
  sf data create record --target-org "$ORG" --sobject Account --values "$values" > /dev/null \
    || die "Could not create the business account $BUSINESS in $ORG: see above, then run: scripts/setup-sample-person.sh $ORG"
  echo "  created the business account $BUSINESS (the Internal Device's Account)"
fi

# 1. The role.
if [ -n "$(v UserRoleId)" ]; then
  echo "  you already have the role $(jq -r '.[0].UserRole.Name // "(unnamed)"' <<< "$mine")"
else
  role_id=$(query "SELECT Id FROM UserRole WHERE DeveloperName = '$ROLE'" | first Id)
  if [ -z "$role_id" ]; then
    warn "$ORG has no role $ROLE yet, so you got no role and no sample Person Account was made. scripts/deploy-salesforce.sh deploys it: run it, then run this script again."
    endstep
    exit 0
  fi
  sf data update record --target-org "$ORG" --sobject User --record-id "$my_id" --values "UserRoleId='$role_id'" > /dev/null
  echo "  you now have the role Care Team Administrator"
fi

# 2. The Person Account. Person Accounts must be on (docs/INSTALL.md, step 3).
person_type=$(sf data query --target-org "$ORG" --json \
  --query "SELECT Id FROM RecordType WHERE SobjectType = 'Account' AND IsPersonType = true AND IsActive = true LIMIT 1" 2>/dev/null \
  | jq -r '.result.records[0].Id // empty' 2>/dev/null || true)
if [ -z "$person_type" ]; then
  note "Person Accounts are not on in $ORG, so no sample Person Account was made. Turn them on (docs/INSTALL.md, step 3: Account Settings > Enable Person Accounts), then run: scripts/setup-sample-person.sh $ORG"
  endstep
  exit 0
fi

email="${SAMPLE_PERSON_EMAIL:-}"
if [ -z "$email" ]; then
  mail=$(v Email)
  case "$mail" in
    *@*) email="${mail%%@*}"; email="${email%%+*}+monitored-person@${mail#*@}" ;;
    *) die "Your user in $ORG has no email address to make the sample person's from. Set SAMPLE_PERSON_EMAIL and run again." ;;
  esac
fi
account=$(query "SELECT Id, PersonContactId FROM Account WHERE IsPersonAccount = true AND PersonEmail = '$email' ORDER BY CreatedDate LIMIT 1")
account_id=$(first Id <<< "$account")
if [ -n "$account_id" ]; then
  echo "  the Person Account for $email exists"
else
  sf data create record --target-org "$ORG" --sobject Account --values \
    "RecordTypeId='$person_type' FirstName='$FIRST' LastName='$LAST' PersonEmail='$email'" > /dev/null
  account=$(query "SELECT Id, PersonContactId FROM Account WHERE IsPersonAccount = true AND PersonEmail = '$email' ORDER BY CreatedDate LIMIT 1")
  account_id=$(first Id <<< "$account")
  [ -n "$account_id" ] || die "The Person Account for $email was created but $ORG does not return it. Look for it in the Accounts tab."
  echo "  created the Person Account $FIRST $LAST ($email)"
fi
contact_id=$(first PersonContactId <<< "$account")

# 3. Its portal login.
login=$(query "SELECT Id, Username FROM User WHERE ContactId = '$contact_id' LIMIT 1")
user=$(first Username <<< "$login")
user_id=$(first Id <<< "$login")
if [ -n "$user" ]; then
  echo "  its portal login $user exists"
else
  profile=$(query "SELECT Id FROM Profile WHERE Name = '$PROFILE'" | first Id)
  if [ -z "$profile" ]; then
    note "$ORG has no '$PROFILE' profile (Digital Experiences off, or no Customer Community licence), so the sample person has no portal login yet. Turn on Digital Experiences (docs/INSTALL.md, step 3), then run: scripts/setup-sample-person.sh $ORG"
    endstep
    exit 0
  fi
  org15=$(tr '[:upper:]' '[:lower:]' <<< "${org_id:0:15}")
  user="monitored-person.$org15@${me#*@}"
  allow_standard_external_profiles
  if ! out=$(sf data create record --target-org "$ORG" --sobject User --values \
    "Username='$user' FirstName='$FIRST' LastName='$LAST' Alias='monitor' CommunityNickname='monitored-person-$org15' Email='$email' ContactId='$contact_id' ProfileId='$profile' TimeZoneSidKey='$(v TimeZoneSidKey)' LocaleSidKey='$(v LocaleSidKey)' EmailEncodingKey='$(v EmailEncodingKey)' LanguageLocaleKey='$(v LanguageLocaleKey)'" 2>&1); then
    printf '%s\n' "$out" >&2
    case "$out" in
      *"standard external profiles"*)
        die "$ORG still refuses users on '$PROFILE'. Setup > Digital Experiences > Settings: tick Allow using standard external profiles for self-registration, user creation, and login > Save, then run: scripts/setup-sample-person.sh $ORG" ;;
      *) die "Could not create the portal login $user: see above, then run: scripts/setup-sample-person.sh $ORG" ;;
    esac
  fi
  user_id=$(query "SELECT Id FROM User WHERE Username = '$user'" | first Id)
  echo "  created its portal login $user ($PROFILE)"
fi

# 4. Its permission sets: once each, and only those the org has.
for set in "${SETS[@]}"; do
  if [ "$(query "SELECT Id FROM PermissionSet WHERE Name = '$set'" | jq length)" = "0" ]; then
    warn "$ORG has no $set yet, so $user did not get it. scripts/install.sh deploys it: run it, then run this script again."
  elif [ "$(query "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = '$set' AND AssigneeId = '$user_id'" | jq length)" != "0" ]; then
    echo "  it already holds $set"
  else
    sf org assign permset --name "$set" --on-behalf-of "$user" --target-org "$ORG" > /dev/null
    echo "  it now holds $set"
  fi
done

echo "  its portal username is $user: set its password when a use case scenario first signs in (docs/TRY-IT.md, scenario 7)"
endstep
