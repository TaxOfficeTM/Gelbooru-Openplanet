bool browserShown = false;
bool loading = false;
string inputTags = "";
array<Post@> openPosts;
int spaceAvailable;
int newTab=-1;
int currentPage = 1;
bool selectBrowseTab = false;
const vec4 TAG_ARTIST = vec4(0.7, 0.1, 0.1, 1);
const vec4 TAG_COPYRIGHT = vec4(0.9, 0.0, 0.7, 1);
const vec4 TAG_CHARACTER = vec4(0.1, 0.9, 0.1, 1);
const vec4 TAG_GENERAL = vec4(0.3, 0.3, 1, 1);
const vec4 TAG_META = vec4(0.8, 0.5, 0.0, 1);
const vec4 TAG_SEARCH = vec4(0.35, 0.35, 0.35, 1);
const vec2 BUTTON_PADDING = vec2(12, 12);
UI::Font@ bigFont;
UI::Font@ sideFont;

void Main(){
    if(Setting_FirstTimeUse){
        Setting_FirstTimeUse=false;
        UI::ShowNotification(Icons::Camera + " Gelbooru browser", "Please head to the settings to enable the plugin!", UI::HSV(0.33, 0.33, 0.33), 10000);
    }
    if (!Setting_isOverEighteen) return;
    @bigFont = UI::LoadFont("DroidSans-Bold.ttf", 32);
    @sideFont = UI::LoadFont("DroidSans.ttf", 22);
    // With delete-on-exit, also empty it here in case the last session didn't get to (crash)
    if (Setting_VideoDeleteOnExit) Video::ClearCache(); else Video::TrimCache();
}

void OnDestroyed(){
    // The DLL's decoder threads must stop before the plugin (and the DLL) is unloaded
    for (uint i = 0; i < openPosts.Length; i++) openPosts[i].closePlayer();
    Video::ShutdownAll();
    if (Setting_VideoDeleteOnExit) Video::ClearCache(); // the players are closed, so every file can go
}

void StartSearch(){
    if (loading) return;
    loading = true; // set right away so a second click in the same frame doesn't start another search
    startnew(SearchAsync, Tags(inputTags.Split(" "), currentPage));
}

// Replaces the search with this tag and runs it
void SearchForTag(const string &in tag){
    inputTags = tag;
    currentPage = 1;
    selectBrowseTab = true;
    StartSearch();
}

// Adds the tag to the search box without searching
// The tags currently in the search box, rebuilt only when the search text changes
dictionary searchTagSet;
string searchTagSetSource = "";

bool IsTagInSearch(const string &in tag){
    if (inputTags != searchTagSetSource){
        searchTagSetSource = inputTags;
        searchTagSet.DeleteAll();
        auto current = inputTags.Split(" ");
        for (uint i = 0; i < current.Length; i++){
            if (current[i] != "") searchTagSet.Set(current[i], true);
        }
    }
    return searchTagSet.Exists(tag);
}

// Removes every occurrence of the tag from the search box without searching
void RemoveTagFromSearch(const string &in tag){
    auto current = inputTags.Split(" ");
    array<string> kept;
    for (uint i = 0; i < current.Length; i++){
        if (current[i] != "" && current[i] != tag) kept.InsertLast(current[i]);
    }
    inputTags = JoinStrings(kept, " ");
}

array<string> SearchTerms(){
    array<string> terms;
    auto raw = inputTags.Split(" ");
    for (uint i = 0; i < raw.Length; i++){
        if (raw[i] != "") terms.InsertLast(raw[i]);
    }
    return terms;
}

// tag <-> -tag for the term at this position in the search box
void ToggleSearchTermNegation(uint index){
    auto terms = SearchTerms();
    if (index >= terms.Length) return;
    terms[index] = terms[index].StartsWith("-") ? terms[index].SubStr(1) : "-" + terms[index];
    inputTags = JoinStrings(terms, " ");
}

void RemoveSearchTerm(uint index){
    auto terms = SearchTerms();
    if (index >= terms.Length) return;
    terms.RemoveAt(index);
    inputTags = JoinStrings(terms, " ");
}

void AddTagToSearch(const string &in tag){
    if (IsTagInSearch(tag)) return;
    string trimmed = inputTags.Trim();
    inputTags = trimmed == "" ? tag : trimmed + " " + tag;
}

void RenderMenu(){
    if (!Setting_isOverEighteen) return;
    if(UI::MenuItem(Icons::Camera+" Gelbooru browser window", "", browserShown)){
        browserShown = !browserShown;
    }
}

void Render(){
    // Videos pause while their tab (or the whole window) isn't shown
    Video::frameCounter++;
    for (uint i = 0; i < openPosts.Length; i++){
        if (openPosts[i].player !is null) openPosts[i].player.CheckHidden();
    }
    if (!Setting_isOverEighteen) return;
    if (!browserShown) return;

    UI::SetNextWindowSize(int(Window_Size.x), int(Window_Size.y));
    UI::SetNextWindowPos(50, 50);
    if (UI::Begin(Icons::Camera + " Gelbooru browser", browserShown, UI::WindowFlags::NoCollapse | UI::WindowFlags::HorizontalScrollbar)){
        Window_Size = UI::GetWindowSize();
        UI::BeginTabBar("Tabs");
        if(UI::BeginTabItem(Icons::Search + " Browse", selectBrowseTab ? UI::TabItemFlags::SetSelected : 0)){
            selectBrowseTab = false;
            inputTags = UI::InputText("Enter some tags", inputTags, 0);
            bool editingSearch = UI::IsItemActive();
            UI::SameLine();
            bool clicked = false;
            if(UI::Button("Search") || UI::IsKeyPressed(UI::Key::Enter)){
                clicked = true;
                currentPage=1;
            }
            // The current search terms as tag buttons. A term counts as finished (and gets its
            // colour fetched) once a space follows it, or when the search box isn't being typed in.
            auto searchTerms = SearchTerms();
            if (searchTerms.Length > 0){
                array<bool> complete;
                bool lastStillTyped = editingSearch && !inputTags.EndsWith(" ");
                for (uint t = 0; t < searchTerms.Length; t++){
                    complete.InsertLast(!(lastStillTyped && t == searchTerms.Length - 1));
                }
                spaceAvailable = int(UI::GetWindowSize().x);
                renderSearchTerms(searchTerms, complete);
                UI::NewLine();
            }

            if (loading){
                UI::Text("Loading...");
            } else if (lastError != ""){
                UI::Text("\\$f00" + lastError);
                if (UI::Button("Retry")) clicked = true;
            } else if (!hasSearched){
                UI::Text("Nothing there!");
            } else if (searchResults.Length == 0){
                UI::Text("No results!");
            } else {
                if(UI::BeginTable("images", Window_ImagesPerRow)){
                    for (uint i = 0; i < searchResults.Length; i++){
                        auto post = searchResults[i];
                        if (!post.isDisplayable()) continue;
                        UI::TableNextColumn();
                        auto img = Images::CachedFromURL(post.getDisplayUrl(Setting_LowResImages));
                        if (img.m_texture !is null){
                            vec2 thumbSize = img.m_texture.GetSize();
                            UI::Image(img.m_texture, vec2(
                                UI::GetWindowSize().x/Window_ImagesPerRow - Window_ImageGap,
                                thumbSize.y * ((UI::GetWindowSize().x/Window_ImagesPerRow - 30)/thumbSize.x)
                            ));
                            if (UI::IsItemClicked()){
                                bool add=true;
                                for(uint p = 0; p<openPosts.Length; p++){
                                    if (openPosts[p].getId()==post.getId()){
                                        add=false;
                                        newTab=p;
                                    }
                                }
                                if(add){
                                    post.requestTagTypes();
                                    openPosts.InsertLast(post);
                                    newTab=openPosts.Length-1;
                                }
                            }
                            if (!post.isStatic()) UI::Text(Icons::Play + " " + post.mediaLabel());
                        } else {
                            UI::Text(img.m_error != "" ? "\\$f00Image failed to load (" + img.m_error + ")" : "Image is loading...");
                        }
                    }
                    UI::EndTable();
                }
                UI::BeginDisabled(currentPage == 1);
                if(UI::Button("Previous")){
                    currentPage--;
                    clicked=true;
                }
                UI::EndDisabled();
                UI::SameLine();
                UI::BeginDisabled(currentPage * Query_searchLimit >= totalCount);
                if(UI::Button("Next")){
                    clicked=true;
                    currentPage++;
                }
                UI::EndDisabled();
                UI::SameLine();
                UI::Text("Page " + currentPage + " (" + totalCount + " posts)");
            }
            if (clicked){
                StartSearch();
            }
            UI::EndTabItem();
        }
        for(uint i = 0; i<openPosts.Length; i++){
            bool open = true;
            string name = "#" + openPosts[i].getId();
            if (name=="#") continue;
            if(UI::BeginTabItem(name, open, newTab==int(i)?UI::TabItemFlags::SetSelected:0)){
                if(newTab>-1)newTab=-1;
                if (!openPosts[i].isZoomed){
                    if(UI::BeginTable("postpage", 2, UI::TableFlags::SizingStretchProp)){
                        UI::TableSetupColumn("", UI::TableColumnFlags::WidthFixed);
                        UI::TableSetupColumn("", UI::TableColumnFlags::WidthFixed);
                        UI::TableNextColumn();
                        auto img = Images::CachedFromURL(openPosts[i].getDisplayUrl(Setting_LowResImages));
                        auto player = openPosts[i].getPlayer();
                        if (player !is null){
                            // Sized from the post's dimensions so the layout doesn't jump when frames arrive
                            vec2 videoSize = vec2(Math::Max(1, openPosts[i].width), Math::Max(1, openPosts[i].height));
                            if (img.m_texture !is null && (openPosts[i].width <= 0 || openPosts[i].height <= 0)) videoSize = img.m_texture.GetSize();
                            float ratio = Math::Min((UI::GetWindowSize().x / 1.5)/videoSize.x, (UI::GetWindowSize().y - 140) /videoSize.y);
                            player.Render(videoSize * ratio, img.m_texture);
                        } else {
                            if (img.m_texture !is null){
                                vec2 thumbSize = img.m_texture.GetSize();
                                float ratio = Math::Min((UI::GetWindowSize().x / 1.5)/thumbSize.x, (UI::GetWindowSize().y - 100) /thumbSize.y);
                                UI::Image(img.m_texture, vec2(
                                    thumbSize.x * ratio,
                                    thumbSize.y * ratio
                                ));
                            } else {
                                UI::Text(img.m_error != "" ? "\\$f00Image failed to load (" + img.m_error + ")" : "Image is loading...");
                            }
                            if(openPosts[i].isStatic() && UI::IsItemClicked()){
                                openPosts[i].isZoomed = true;
                            }
                            if (!openPosts[i].isStatic()){
                                UI::Text("\\$888" + Icons::Play + " " + openPosts[i].mediaLabel() + " - thumbnail only, open it in your browser to play it");
                                if (openPosts[i].isPlayable() && Video::loadError != "") Tooltip("In-game playback is off: " + Video::loadError);
                            }
                        }
                        UI::TableNextColumn();
                        UI::PushFont(bigFont);
                        UI::Text(name);
                        UI::PopFont();
                        UI::PushFont(sideFont);
                        auto artists = openPosts[i].artist;
                        if (artists.Length > 0){
                            UI::Text("Artist" + (artists.Length > 1 ? "s : " : " : ") + JoinStrings(artists, ", "));
                        }
                        int score = openPosts[i].score;
                        UI::Text("Score : " + (score > 0 ? "\\$0f0" : (score < 0 ? "\\$f00" : "\\$bb0")) + score);
                        UI::Text("Rating : " + openPosts[i].getRating(true));

                        UI::Text("Size : " + openPosts[i].width + "x" + openPosts[i].height);
                        if (!openPosts[i].tagTypesLoaded) UI::Text("\\$888Loading tag categories...");

                        UI::PopFont();

                        if (UI::Button("Open in browser")){
                            OpenBrowserURL(openPosts[i].getPostUrl());
                        }
                        UI::SameLine();
                        if(UI::Button(openPosts[i].isStatic() ? "Copy Image Link" : "Copy File Link")){
                            IO::SetClipboard(openPosts[i].getOriginalUrl());
                        }

                        
    
                        UI::EndTable();
                    }
                    spaceAvailable = int(UI::GetWindowSize().x);
                    
                    renderTagList(openPosts[i].artist, TAG_ARTIST);
                    renderTagList(openPosts[i].copyright, TAG_COPYRIGHT);
                    renderTagList(openPosts[i].character, TAG_CHARACTER);
                    renderTagList(openPosts[i].general, TAG_GENERAL);
                    renderTagList(openPosts[i].meta, TAG_META);
                    
                    
                    UI::EndTabItem();
                } else {
                    openPosts[i].zoom = Zoom::Render(openPosts[i].zoom);
                    auto img = Images::CachedFromURL(openPosts[i].getUrl());
                    if (img.m_texture !is null){
                        vec2 thumbSize = img.m_texture.GetSize();
                        UI::Image(img.m_texture, vec2(
                            thumbSize.x * openPosts[i].zoom,
                            thumbSize.y * openPosts[i].zoom
                        ));
                        if (UI::IsItemClicked()){
                            openPosts[i].isZoomed = false;
                        }
                    } else {
                        UI::Text(img.m_error != "" ? "\\$f00Image failed to load (" + img.m_error + ")" : "Image is loading...");
                    }
                    UI::EndTabItem();
                }
            }
            if (!open){
                openPosts[i].closePlayer();
                openPosts.RemoveAt(i--);
            }
        }
        UI::EndTabBar();
    }
    UI::End();
}