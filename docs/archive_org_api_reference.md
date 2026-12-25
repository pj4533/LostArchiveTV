# archive.org Addresses

What the app asks the Internet Archive for. `ArchiveAddress` makes the addresses of metadata, files and pictures.

| Address | Used for |
| --- | --- |
| `https://archive.org/metadata/<identifier>` | Details and files of an item |
| `https://archive.org/download/<identifier>/<file>` | The permanent address of a file. It redirects to a server that has it |
| `https://archive.org/services/img/<identifier>` | The picture of an item |
| `https://archive.org/details/<identifier>` | The page of an item, opened by the archive button |

The app does not search with the Archive's own API. The identifiers of the home feed come with the app in `identifiers.sqlite`, and [search](pinecone_search.md) uses an index of its own.

## Metadata

`ArchiveService.fetchMetadata(for:)` reads these parts of the answer:

```json
{
  "metadata": { "identifier": "example", "title": "Example", "description": "..." },
  "files": [ { "name": "movie.mp4", "format": "h.264", "size": "123456789", "length": "83.5" } ],
  "alternate_locations": { "workable": [ { "server": "...", "dir": "..." } ] }
}
```

- `title` and `description` can be a text or a list of texts.
- `length` can be seconds (`83.5`) or a time (`1:23`). It can also be missing or wrong.
- An item that does not exist, or was removed, answers with an empty object and status 200, not with an error.
- `PlayableFileSelector` chooses the files that iOS can play, one for each video in the item.
- An answer is used again for 30 minutes at most, because items move between servers.

How the app chooses between the servers is described in [preloading_and_cacheing.md](preloading_and_cacheing.md#addresses-and-retries).

The Archive's own reference is at <https://archive.org/developers/>.
