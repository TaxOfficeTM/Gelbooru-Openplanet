const string GELBOORU_BASE = "https://gelbooru.com/index.php?page=dapi&json=1";

array<Post@> searchResults;
int totalCount = 0;
bool hasSearched = false;
string lastError = "";

string ApiAuth(){
    if (Setting_ApiKey == "" || Setting_UserId == "") return "";
    return "&api_key=" + Net::UrlEncode(Setting_ApiKey) + "&user_id=" + Net::UrlEncode(Setting_UserId);
}

/**
 * Performs a GET on the Gelbooru API and returns the parsed JSON.
 * On failure, sets lastError and returns a Null json value.
 */
Json::Value ApiGet(const string &in url){
    auto req = Net::HttpRequest();
    req.Method = Net::HttpMethod::Get;
    req.Headers['User-Agent'] = "Gelbooru Browser For Openplanet/0.1";
    req.Url = url + ApiAuth();
    if (Setting_VerboseLog) trace("API request: " + url); // logged without credentials
    req.Start();
    while (!req.Finished()) {
        yield();
    }
    if (req.ResponseCode() != 200){
        lastError = "Gelbooru returned HTTP " + req.ResponseCode()
            + (req.ResponseCode() == 401 || req.ResponseCode() == 403 ? " - check your API key and user ID in the settings." : ".");
        return Json::Parse("null");
    }
    try {
        return Json::Parse(req.String());
    } catch {
        lastError = "Gelbooru sent a response that isn't valid JSON - it may be down, try again later.";
        return Json::Parse("null");
    }
}

/**
 * Gelbooru gives a single object instead of an array in some cases, and omits the key when empty.
 * This always gives back an array.
 */
Json::Value JsonList(Json::Value parent, const string &in key){
    if (parent.GetType() != Json::Type::Object || !parent.HasKey(key)) return Json::Array();
    Json::Value v = parent[key];
    if (v.GetType() == Json::Type::Array) return v;
    auto arr = Json::Array();
    if (v.GetType() == Json::Type::Object) arr.Add(v);
    return arr;
}

void SearchAsync(ref@ _tags){
    auto tagsc = cast<Tags>(_tags);
    loading = true;
    lastError = "";
    string url = GELBOORU_BASE + "&s=post&q=index&limit=" + Query_searchLimit
        + "&pid=" + (tagsc.page - 1)
        + "&tags=" + tagsc.toUrl();
    auto json = ApiGet(url);

    searchResults.RemoveRange(0, searchResults.Length);
    totalCount = 0;
    if (json.GetType() == Json::Type::Object){
        if (json.HasKey("@attributes") && json["@attributes"].HasKey("count")){
            totalCount = json["@attributes"]["count"];
        }
        auto posts = JsonList(json, "post");
        for (uint i = 0; i < posts.Length; i++){
            searchResults.InsertLast(Post(posts[i]));
        }
    } else if (lastError == ""){
        lastError = "Unexpected response from Gelbooru.";
    }
    hasSearched = true;
    loading = false;
}


/*
 * Tag categories, shared by the post tabs and the search box.
 * Every name is only ever requested once: the answer (or TAGTYPE_UNKNOWN when
 * Gelbooru doesn't know the tag) is kept for the rest of the session.
 */
const int64 TAGTYPE_UNKNOWN = -1;
dictionary tagTypeCache;     // tag name -> int64 type
dictionary tagTypeQueued;    // names waiting for or in a request
array<string> tagTypeQueue;
bool tagTypeFetchRunning = false;
uint64 tagTypeRetryAt = 0;     // after a failed request, wait until this Time::Now before trying again
uint tagTypeFailures = 0;

bool TryGetTagType(const string &in name, int64 &out type){
    type = TAGTYPE_UNKNOWN;
    return tagTypeCache.Get(name, type);
}

// Asks for these tags' categories in the background (cached and already queued names are skipped)
void QueueTagTypes(const array<string> &in names){
    for (uint i = 0; i < names.Length; i++){
        if (names[i] == "" || tagTypeCache.Exists(names[i]) || tagTypeQueued.Exists(names[i])) continue;
        tagTypeQueued.Set(names[i], true);
        tagTypeQueue.InsertLast(names[i]);
    }
    if (!tagTypeFetchRunning && tagTypeQueue.Length > 0 && Time::Now >= tagTypeRetryAt){
        tagTypeFetchRunning = true;
        startnew(FetchQueuedTagTypesAsync);
    }
}

bool AreTagTypesKnown(const array<string> &in names){
    for (uint i = 0; i < names.Length; i++){
        if (!tagTypeCache.Exists(names[i])) return false;
    }
    return true;
}

void FetchQueuedTagTypesAsync(){
    const uint CHUNK = 100;
    while (tagTypeQueue.Length > 0){
        uint count = Math::Min(int(CHUNK), int(tagTypeQueue.Length));
        array<string> batch;
        for (uint i = 0; i < count; i++) batch.InsertLast(tagTypeQueue[i]);
        tagTypeQueue.RemoveRange(0, count);

        auto json = ApiGet(GELBOORU_BASE + "&s=tag&q=index&limit=" + CHUNK + "&names=" + Net::UrlEncode(JoinStrings(batch, " ")));
        if (json.GetType() == Json::Type::Null){
            // Request failed: put the batch back and wait longer after each failure in a row
            // (5s, 10s, ... up to a minute), so a bad API key or an outage doesn't spam Gelbooru.
            for (uint i = 0; i < batch.Length; i++) tagTypeQueue.InsertAt(i, batch[i]);
            tagTypeFailures++;
            tagTypeRetryAt = Time::Now + Math::Min(5000 * int(tagTypeFailures), 60000);
            break;
        }
        tagTypeFailures = 0;
        auto tagList = JsonList(json, "tag");
        for (uint t = 0; t < tagList.Length; t++){
            tagTypeCache.Set(HtmlUnescape(JsonStr(tagList[t], "name")), JsonInt(tagList[t], "type"));
        }
        for (uint i = 0; i < batch.Length; i++){
            if (!tagTypeCache.Exists(batch[i])) tagTypeCache.Set(batch[i], TAGTYPE_UNKNOWN);
            tagTypeQueued.Delete(batch[i]);
        }
    }
    tagTypeFetchRunning = false;
}
