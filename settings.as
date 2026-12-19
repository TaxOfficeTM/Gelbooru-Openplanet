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

[Setting name="Show videos and animations" category="Gelbooru" description="Videos and GIFs can't play in Openplanet: they show as a thumbnail you can open in your browser."]
bool Setting_ShowAnimated = true;

[Setting name="Limit of posts" category="Gelbooru" min=1 max=100]
int Query_searchLimit = 10;

[Setting name="Load sample instead of full image" category="Gelbooru" description="This will load images that have a lower quality. The difference is barely noticeable in the browser but becomes more apparent when looking at the image."]
bool Setting_LowResImages = false;
