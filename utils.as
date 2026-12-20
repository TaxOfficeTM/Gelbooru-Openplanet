class Tags{
    array<string> tags;
    int page;
    Tags(array<string> s, int p){
        tags = s;
        page = p;
    }
    string toUrl(){
        array<string> all;
        if (!Setting_ShowAnimated){
            all.InsertLast("-animated");
            all.InsertLast("-video");
        }
        if (Setting_SafeOnly) all.InsertLast("rating:general");
        for (uint i = 0; i < this.tags.Length; i++){
            if (this.tags[i] != "") all.InsertLast(this.tags[i]);
        }
        string r;
        for (uint i = 0; i < all.Length; i++){
            if (i > 0) r += "+";
            r += Net::UrlEncode(all[i]);
        }
        return r;
    }
};

// Gelbooru's API returns tags (and a few other strings) HTML-escaped.
string HtmlUnescape(const string &in s){
    return s.Replace("&#039;", "'").Replace("&quot;", "\"").Replace("&lt;", "<").Replace("&gt;", ">").Replace("&amp;", "&");
}

string JsonStr(Json::Value j, const string &in key){
    if (!j.HasKey(key)) return "";
    Json::Value v = j[key];
    if (v.GetType() == Json::Type::String){ string r = v; return r; }
    if (v.GetType() == Json::Type::Number){ double n = v; return "" + int64(n); }
    return "";
}

int64 JsonInt(Json::Value j, const string &in key){
    if (!j.HasKey(key)) return 0;
    Json::Value v = j[key];
    if (v.GetType() == Json::Type::Number){ double n = v; return int64(n); } // Json::Value has no int64 conversion
    if (v.GetType() == Json::Type::String){ string str = v; return Text::ParseInt64(str); }
    return 0;
}

// Gelbooru tag types, as returned by the tag API
const int TAGTYPE_GENERAL = 0;
const int TAGTYPE_ARTIST = 1;
const int TAGTYPE_COPYRIGHT = 3;
const int TAGTYPE_CHARACTER = 4;
const int TAGTYPE_META = 5;

/**
 * Post is the class representing a Gelbooru post, with tags, the image, etc.
 * Gelbooru only gives the tags as one string without categories, so the categories
 * are fetched from the tag API in the background once the post is opened.
 */
class Post{
    uint64 id;
    string fileUrl;
    string sampleUrl;
    string previewUrl;
    string originalUrl; // the uploaded file: for videos, file_url can be an mp4 Gelbooru made from it
    string ext;         // extension of the original file
    string rating;
    int score;
    int width;
    int height;
    array<string> allTags;
    array<string> artist;
    array<string> copyright;
    array<string> character;
    array<string> general;
    array<string> meta;
    bool tagTypesRequested = false;
    bool tagTypesLoaded = false;
    bool isZoomed = false;
    float zoom = 1.0;
    VideoPlayer@ player;

    Post(){}
    Post(Json::Value j){
        id = uint64(JsonInt(j, "id"));
        fileUrl = JsonStr(j, "file_url");
        sampleUrl = JsonStr(j, "sample_url");
        if (sampleUrl == "") sampleUrl = fileUrl; // no sample when the image is already small
        previewUrl = JsonStr(j, "preview_url"); // always a still JPEG, also for videos
        rating = JsonStr(j, "rating");
        score = int(JsonInt(j, "score"));
        width = int(JsonInt(j, "width"));
        height = int(JsonInt(j, "height"));

        string image = JsonStr(j, "image");
        auto parts = image.Split(".");
        ext = parts[parts.Length-1].ToLower();
        // "image" is the original file's name; it lives in the same folder as file_url
        originalUrl = (image != "" && fileUrl != "") ? ReplaceFileName(fileUrl, image) : fileUrl;

        auto split = JsonStr(j, "tags").Split(" ");
        for (uint i = 0; i < split.Length; i++){
            if (split[i] != "") allTags.InsertLast(HtmlUnescape(split[i]));
        }
        general = allTags; // until the categories are known
    }

    // A still image Openplanet can show at full quality
    bool isStatic(){
        return ext == "png" || ext == "jpg" || ext == "jpeg";
    }

    // Videos and GIFs the in-game player can handle
    bool isPlayable(){
        return ext == "webm" || ext == "mp4" || ext == "gif";
    }

    // The post's player, created on first use; null when it can't play here (still image, no DLL)
    VideoPlayer@ getPlayer(){
        if (player is null && isPlayable() && fileUrl != "" && Video::Available()){
            auto parts = fileUrl.Split(".");
            @player = VideoPlayer(fileUrl, id + "." + parts[parts.Length-1].ToLower());
        }
        return player;
    }

    void closePlayer(){
        if (player is null) return;
        player.Close();
        @player = null;
    }

    bool isDisplayable(){
        if (fileUrl == "") return false;
        return isStatic() || previewUrl != "";
    }

    // "Video (webm)", "Animated GIF", ... or "" for a still image
    string mediaLabel(){
        if (isStatic()) return "";
        if (ext == "webm" || ext == "mp4") return "Video (" + ext + ")";
        if (ext == "gif") return "Animated GIF";
        return ext.ToUpper() + " file";
    }

    // What to show in the plugin: the image itself, or the thumbnail for videos and animations
    string getDisplayUrl(bool lowRes){
        if (!isStatic()) return previewUrl;
        return lowRes ? sampleUrl : fileUrl;
    }

    string getUrl(){ return fileUrl; }
    string getOriginalUrl(){ return originalUrl; }

    string getSampleUrl(){ return sampleUrl; }
    string getPostUrl(){ return "https://gelbooru.com/index.php?page=post&s=view&id=" + id; }
    uint64 getId(){ return id; }

    void requestTagTypes(){
        if (tagTypesRequested) return;
        tagTypesRequested = true;
        startnew(CoroutineFunc(this.FetchTagTypesAsync));
    }

    void FetchTagTypesAsync(){
        QueueTagTypes(allTags); // tags seen on other posts or in the search are already cached
        while (!AreTagTypesKnown(allTags)){
            QueueTagTypes(allTags); // restarts the fetch once the wait after a failed request is over
            sleep(500);
        }

        array<string> g, a, co, ch, m;
        for (uint i = 0; i < allTags.Length; i++){
            int64 type;
            TryGetTagType(allTags[i], type);
            if (type == TAGTYPE_ARTIST) a.InsertLast(allTags[i]);
            else if (type == TAGTYPE_COPYRIGHT) co.InsertLast(allTags[i]);
            else if (type == TAGTYPE_CHARACTER) ch.InsertLast(allTags[i]);
            else if (type == TAGTYPE_META) m.InsertLast(allTags[i]);
            else g.InsertLast(allTags[i]);
        }
        general = g; artist = a; copyright = co; character = ch; meta = m;
        tagTypesLoaded = true;
    }

    /**
     * if formatted is true, will return colored and verbose output
     * else, will return the raw rating (general, sensitive, questionable, explicit)
     */
    string getRating(bool formatted){
        if (!formatted) return rating;
        if (rating == "general") return "\\$0f0General";
        if (rating == "sensitive") return "\\$9c0Sensitive";
        if (rating == "questionable") return "\\$cc1Questionable";
        if (rating == "explicit") return "\\$f00Explicit";
        return rating;
    }
};



// https://host/images/aa/bb/file.mp4 + other.webm -> https://host/images/aa/bb/other.webm
string ReplaceFileName(const string &in url, const string &in fileName){
    auto parts = url.Split("/");
    parts[parts.Length-1] = fileName;
    return JoinStrings(parts, "/");
}

string JoinStrings(const array<string> &in parts, const string &in sep){
    string r;
    for (uint i = 0; i < parts.Length; i++){
        if (i > 0) r += sep;
        r += parts[i];
    }
    return r;
}

void Tooltip(const string &in text){
    if (!UI::IsItemHovered()) return;
    UI::BeginTooltip();
    UI::Text(text);
    UI::EndTooltip();
}

bool ColoredButton(const string &in text, vec4 rgb, vec2 size){
    UI::PushStyleColor(UI::Col::Button, rgb);
    UI::PushStyleColor(UI::Col::ButtonHovered, rgb);
    UI::PushStyleColor(UI::Col::ButtonActive, rgb);
    bool r = UI::Button(text, size);
    UI::PopStyleColor(3);
    return r;
}

vec4 TagTypeColor(int64 type){
    if (type == TAGTYPE_ARTIST) return TAG_ARTIST;
    if (type == TAGTYPE_COPYRIGHT) return TAG_COPYRIGHT;
    if (type == TAGTYPE_CHARACTER) return TAG_CHARACTER;
    if (type == TAGTYPE_META) return TAG_META;
    if (type == TAGTYPE_UNKNOWN) return TAG_SEARCH;
    return TAG_GENERAL;
}

const int TAGBUTTON_NONE = 0;
const int TAGBUTTON_MAIN = 1;  // the tag itself was clicked
const int TAGBUTTON_SIDE = 2;  // the "+"/"-" next to it was clicked

/**
 * Draws one tag as two buttons (the tag, then a "+" or "-"), wrapping to a new
 * line when it doesn't fit. Set spaceAvailable before the first one of a row.
 * Returns which of the two buttons was clicked.
 */
int renderTagButton(const string &in tag, vec4 rgb, bool minus, const string &in mainTip, const string &in sideTip){
    vec4 sideColor = vec4(rgb.x * 0.6, rgb.y * 0.6, rgb.z * 0.6, rgb.w);
    // "+" and "-" can differ in width, so size both to the wider one to keep the layout steady
    vec2 sideSize = UI::MeasureString("+") + BUTTON_PADDING;
    vec2 minusSize = UI::MeasureString("-") + BUTTON_PADDING;
    if (minusSize.x > sideSize.x) sideSize = minusSize;
    vec2 tagSize = UI::MeasureString(tag) + BUTTON_PADDING;
    int buttonWidth = int(tagSize.x + sideSize.x + 28);
    if (buttonWidth >= spaceAvailable){
        UI::NewLine();
        spaceAvailable = int(UI::GetWindowSize().x);
    }
    int clicked = TAGBUTTON_NONE;
    UI::PushID(tag); // the "+"/"-" buttons all share a label, so give each tag its own ID scope
    if (ColoredButton(tag, rgb, tagSize)) clicked = TAGBUTTON_MAIN;
    Tooltip(mainTip);
    UI::SameLine();
    if (ColoredButton(minus ? "-" : "+", sideColor, sideSize)) clicked = TAGBUTTON_SIDE;
    Tooltip(sideTip);
    UI::PopID();
    spaceAvailable -= buttonWidth;
    UI::SameLine();
    return clicked;
}

/**
 * A post's tags: click a tag to search for it,
 * "+"/"-" to add it to or remove it from the search box without searching.
 */
void renderTagList(const array<string> &in tags, vec4 rgb){
    for(uint tagindex = 0; tagindex<tags.Length; tagindex++){
        string tag = tags[tagindex];
        bool inSearch = IsTagInSearch(tag);
        int clicked = renderTagButton(tag, rgb, inSearch, "Search for " + tag,
            inSearch ? "Remove " + tag + " from the search" : "Add " + tag + " to the search");
        if (clicked == TAGBUTTON_MAIN) SearchForTag(tag);
        else if (clicked == TAGBUTTON_SIDE){
            if (inSearch) RemoveTagFromSearch(tag); else AddTagToSearch(tag);
        }
    }
}

/**
 * The name to look a search term up by, or "" for terms that aren't plain tags
 * (rating:, sort:, wildcards, OR groups...).
 */
string SearchTermTagName(const string &in term){
    string name = term;
    if (name.StartsWith("-") || name.StartsWith("~")) name = name.SubStr(1);
    if (name == "" || name.Contains(":") || name.Contains("*") || name.Contains("{") || name.Contains("}")) return "";
    return name;
}

/**
 * The search box's terms: click a term to toggle between including and excluding it (tag <-> -tag),
 * "-" to remove it. `complete` says which terms are finished being typed: only those get their
 * colour looked up, so typing doesn't send a request per keystroke.
 */
void renderSearchTerms(const array<string> &in terms, const array<bool> &in complete){
    array<string> toFetch;
    for (uint i = 0; i < terms.Length; i++){
        string name = SearchTermTagName(terms[i]);
        int64 type = TAGTYPE_UNKNOWN;
        if (name != "" && !TryGetTagType(name, type) && complete[i]) toFetch.InsertLast(name);
        bool excluded = terms[i].StartsWith("-");
        UI::PushID("term" + i); // the same term can be typed twice
        int clicked = renderTagButton(terms[i], TagTypeColor(type), true,
            excluded ? "Include " + terms[i].SubStr(1) + " instead" : "Exclude " + terms[i] + " instead",
            "Remove " + terms[i] + " from the search");
        UI::PopID();
        if (clicked == TAGBUTTON_MAIN) ToggleSearchTermNegation(i);
        else if (clicked == TAGBUTTON_SIDE) RemoveSearchTerm(i);
    }
    if (toFetch.Length > 0) QueueTagTypes(toFetch);
}
