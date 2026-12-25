# API Values

The app needs values that must never be in the repository: the keys for OpenAI and Pinecone, the Pinecone host, and the token for Mixpanel.

`EnvironmentService` looks for each value in two places, in this order:

1. The environment of the process. This is how development builds get them.
2. The `Secrets` struct. This is how release builds get them, because an installed app has no environment.

In the repository, `SecretsTemplate.swift` defines `Secrets` with placeholders such as `${OPENAI_API_KEY}`. A value that is still a placeholder counts as missing. Without the values, search and similar videos show an error, and everything else works.

## Development

Use a scheme named `LostArchiveTV-Dev` with "Shared" turned off, and set the environment variables in its Run action (see the README). `scripts/swipetest.py` and `scripts/testflight.sh` read them from there and never print them.

## Releases

- **`scripts/testflight.sh`** copies the committed HEAD to a temporary directory, replaces the placeholders there, builds, and deletes the copy. The checkout never holds the values.
- **Xcode Cloud** runs `ci_scripts/ci_pre_xcodebuild.sh`, which writes `Secrets.swift` from the template and deletes the template. It stops the build if a value is missing. See [xcode_cloud_env.md](xcode_cloud_env.md).

## Rules

- Never commit real values. `Secrets.swift` is in `.gitignore`, but adding one by hand does not compile: the template already defines `Secrets`.
- Never log request headers, because they hold the keys.
- The values are part of the released app and can be extracted from it. Limit what each key may do, and replace it if it is misused.
