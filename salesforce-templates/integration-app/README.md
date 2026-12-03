# The Integration External Client App

`scripts/deploy-integration-app.sh` deploys these files once per org (Quick Install Guide, step 5c, and again from `scripts/install.sh`):

- `externalClientApps/`: the app, `Cloud Agentic IoT Integration`. Salesforce requires a contact email on it; the script adds the email of the user the CLI deploys as, so the template holds none.
- `extlClntAppOauthPolicies/`: only holders of `Device_Integration` may sign in (Admin approved users are pre-authorized). Deployed once that permission set exists, after the first Salesforce deploy.

**Not here, on purpose:** OAuth itself (on, scopes `api` and `refresh_token, offline_access`), the JWT certificate, the callback URL and the consumer key, all set in Setup in step 6. A new org refuses OAuth settings (`ExtlClntAppOauthSettings`) deployed without the app's global OAuth settings file in the same deploy (`Enter an OAuth link using the DeveloperOrganizationId:OauthConsumerId format or add an ExtlClntAppGlobalOauthSettings file`). They live in the app's global OAuth settings, which the Metadata API reads and writes only after an admin turns on **Allow Access to OAuth Consumer Secrets via Metadata API**. That would put consumer secrets in reach of every metadata retrieve, so the JWT certificate is uploaded and the consumer key copied by hand (step 5c).

They sit outside `force-app/` so the pipeline never redeploys them.
