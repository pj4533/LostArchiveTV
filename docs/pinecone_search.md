# Semantic Search

The app finds videos by meaning. Text is turned into a vector by OpenAI, and Pinecone returns the videos whose vectors are closest.

## Text search

1. `OpenAIService` gets the vector of the text, with the model `text-embedding-3-large`. The index was made with the same model, and other models do not fit it.
2. `PineconeService` sends the vector and the filter to the `/query` address of the index.
3. `SearchManager` returns one page of 20 results. Pinecone has no pages, so page 3 asks for 60 results and uses the last 20.

## Similar videos

No text is needed: Pinecone is asked with the identifier of the video, whose vector is in the index. The video itself is among the results and is left out. A video that is not in the index has no similar ones.

## Filter

`SearchFilter` becomes a Pinecone filter. It has the years the user chose, and the collections marked as excluded in the database are always left out:

```json
{
  "$and": [
    { "collection": { "$nin": ["an_excluded_collection"] } },
    { "year": { "$gte": 1970, "$lte": 1980 } }
  ]
}
```

Pinecone filters before it compares, so every page is full.

## The index

Each entry has the archive.org identifier as its `id`, the vector, and metadata such as title, description, year and collection. `PineconeMatch` accepts text, numbers and lists for the metadata. The app only reads the index. The tool that fills it is not in this repository.

## Errors

Both services use `URLSession.forSearch()`, which gives up after 15 seconds without an answer. `searchData(for:service:)` turns errors into `NetworkError`, with a text for the user. What the server said is only logged. Request headers are never logged, because they hold the keys.

## Tests

`SearchTests` and `SearchFeedViewModelTests` run against a local server (`SearchBackend`), so they need no keys.
