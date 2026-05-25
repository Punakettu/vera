# Agent guidance for this Drupal site

This codebase is a Composer-managed Drupal site. Local development uses `ddev`.

## Local environment (docker)

Run commands from the project root:

- Start the local environment with `make up`.
- Install PHP dependencies with `docker compose app exec composer install`.
- Run Drush commands with `docker compose app drush <command>` such as `status`, `user:login`,  `cache:rebuild`, and `update:db`.

## Common Drupal workflows

- Apply database updates after code changes with `docker compose app exec drush update:db --yes`.
- Import repository configuration into the site with `docker compose app exec drush config:import --yes`.
- Export site configuration back to the repo with `docker compose app exec drush config:export --yes`.

## Guardrails

- Do not commit secrets or machine-local overrides such as `settings.local.php`.
- Do not edit Drupal core or contributed projects in place.
- Put custom code in `web/modules/custom` and `web/themes/custom`.

## References

- https://www.drupal.org/docs/administering-a-drupal-site/configuration-management/workflow-using-drush
