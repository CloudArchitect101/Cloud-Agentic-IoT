#!/usr/bin/env bash
#
# setup-sample-person.sh - the role and the sample Person Account the patient
# portal and the use case scenarios use (docs/INSTALL.md, step 10, item 8):
#
#   1. Your user gets the role Care Team Administrator (the deploy ships it),
#      unless it already has a role. Salesforce enables a portal user only on
#      an account whose owner has a role ("portal account owner must have a
#      role"), and you own the sample account.
#   2. The sample Person Account, "Test Monitored Person", with your own plus
#      address (you+monitored-person@...) as its email.
#   3. Its portal login: a Customer Community user on that account.
#   4. That user's permission sets: Patient_Portal_User (the site and its API)
#      and AWS_IoT_Relay_Callers (live readings on My monitor).
#   5. On a new user only: Salesforce emails your plus address a link to set
#      the login's password. No password is made, printed or stored here.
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

step "Your role, and the sample Person Account"
display=$(sf org display --target-org "$ORG" --json 2>/dev/null) || die "Could not read $ORG: run sf org login web --alias $ORG."
me=$(jq -r '.result.username // empty' <<< "$display")
org_id=$(jq -r '.result.id // empty' <<< "$display")
[ -n "$me" ] && [ -n "$org_id" ] || die "Could not read your username and the org Id from $ORG."
mine=$(query "SELECT Id, UserRoleId, UserRole.Name, Email, TimeZoneSidKey, LocaleSidKey, EmailEncodingKey, LanguageLocaleKey FROM User WHERE Username = '$me'")
v() { first "$1" <<< "$mine"; }
my_id=$(v Id)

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
new_user=no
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
  sf data create record --target-org "$ORG" --sobject User --values \
    "Username='$user' FirstName='$FIRST' LastName='$LAST' Alias='monitor' CommunityNickname='monitored-person-$org15' Email='$email' ContactId='$contact_id' ProfileId='$profile' TimeZoneSidKey='$(v TimeZoneSidKey)' LocaleSidKey='$(v LocaleSidKey)' EmailEncodingKey='$(v EmailEncodingKey)' LanguageLocaleKey='$(v LanguageLocaleKey)'" > /dev/null
  user_id=$(query "SELECT Id FROM User WHERE Username = '$user'" | first Id)
  new_user=yes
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

# 5. Its password: set by you, from the email Salesforce sends.
if [ "$new_user" = yes ]; then
  if echo "System.resetPassword('$user_id', true);" | sf apex run --target-org "$ORG" > /dev/null 2>&1; then
    note "Salesforce emailed $email a link to set the password for $user. It is the login you sign in to the portal with (docs/TRY-IT.md, scenario 7)."
  else
    note "Set a password for $user: on the portal's sign-in page use Forgot password with that username (the email goes to $email)."
  fi
fi
echo "  sign in to the portal as $user"
endstep
