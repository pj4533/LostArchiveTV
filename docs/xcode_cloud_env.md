# Environment Variables in Xcode Cloud

An environment variable in Xcode Cloud exists only while the app is built, not in the finished app. `ci_scripts/ci_pre_xcodebuild.sh`, which Xcode Cloud runs before each build, therefore writes the values into `Secrets.swift`. See [secure_api_keys.md](secure_api_keys.md).

1. In App Store Connect, open the app, then Xcode Cloud, and edit the workflow.
2. Under Environment, add one variable for each placeholder in `SecretsTemplate.swift`, with the same name.
3. Mark each of them as secret, so that its value is hidden in the logs.

If one is missing, the script names it and stops the build.
