[Setting name="I am 18 years old or older and I understand this plugin might show content unsuitable for children" category="Gelbooru" description="If this checkbox is disabled, the plugin will not display anything."]
bool Setting_isOverEighteen=false;

[Setting name="General rating only" category="Gelbooru" description="Gelbooru has no SFW mirror: this adds rating:general to every search instead."]
bool Setting_SafeOnly = true;

[Setting name="API key" category="Gelbooru" password description="Required: Gelbooru refuses API requests without one (HTTP 401). Find it on gelbooru.com under My Account > Options > API Access Credentials."]
string Setting_ApiKey = "";

[Setting name="User ID" category="Gelbooru" description="Required, goes with the API key (same page on gelbooru.com)."]
string Setting_UserId = "";

[Setting hidden]
bool Setting_FirstTimeUse=true;

[Setting hidden]
bool Setting_VerboseLog=true;

[Setting hidden name="Width and height of the browser window" category="Window"]
vec2 Window_Size = vec2(1000, 700);

[Setting name="Number of Images per row" category="Window" min=1 max=10]
int Window_ImagesPerRow = 2;

[Setting name="Gap between the images" category="Window" min=0 max=100]
int Window_ImageGap = 20;

[Setting name="Show videos and animations" category="Gelbooru" description="Show video and GIF posts in the results. They play in the post tab when gbvideo.dll is in the plugin folder, otherwise they show as a thumbnail you can open in your browser."]
bool Setting_ShowAnimated = true;

[Setting name="Limit of posts" category="Gelbooru" min=1 max=100]
int Query_searchLimit = 10;

[Setting name="Load sample instead of full image" category="Gelbooru" description="This will load images that have a lower quality. The difference is barely noticeable in the browser but becomes more apparent when looking at the image."]
bool Setting_LowResImages = false;

[Setting name="Play videos when opened" category="Video"]
bool Setting_VideoAutoplay = true;

[Setting name="Loop videos" category="Video" description="Whether new videos start with looping on (each video has its own loop toggle)."]
bool Setting_VideoLoop = true;

[Setting name="Volume" category="Video" min=0 max=100]
int Setting_VideoVolume = 50;

[Setting name="Maximum video height" category="Video" min=240 max=1080 description="Videos are decoded at the size they're shown at, but never above this height (and 16:9 of it in width). Higher is sharper when the window is big but costs more per new video frame: about 0.3 ms at 360, 2 ms at 720 and 4 ms at 1080."]
int Setting_VideoMaxHeight = 720;

[Setting name="Video cache size (MB)" category="Video" min=50 max=5000 description="Downloaded videos are kept in the plugin's storage folder so reopening one doesn't download it again. Past this size the oldest are deleted (videos open in a tab are kept)."]
int Setting_VideoCacheMB = 500;

[Setting name="Delete videos when the game closes" category="Video" description="Empties the video cache when the plugin unloads (closing the game, or reloading the plugin), so nothing stays on disk between sessions."]
bool Setting_VideoDeleteOnExit = false;

[SettingsTab name="Video cache"]
void RenderVideoCacheSettings(){
    Video::RefreshCacheInfo();
    UI::Text("Cached videos: " + Video::cacheFiles + " (" + Video::FormatMB(Video::cacheBytes) + " of " + Setting_VideoCacheMB + " MB)");
    UI::TextWrapped("\\$888" + Video::CacheFolder());
    if (UI::Button("Clear video cache")) Video::ClearCache();
    UI::SameLine();
    if (UI::Button("Open folder")) OpenExplorerPath(Video::CacheFolder());
    if (Video::inUse.GetSize() > 0){
        UI::TextWrapped("\\$888Videos open in a tab are kept until their tab is closed.");
    }
    if (Setting_VideoDeleteOnExit) UI::TextWrapped("\\$888The cache is emptied when the game closes.");
}
