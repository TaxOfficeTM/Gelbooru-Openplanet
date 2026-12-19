/***********************************

           CachedImage.as
    This file belongs to Miss at
         github.com/codecat
and was copied (and slightly edited)
        with authorisation.

***********************************/
class CachedImage
{
	string m_url;
	UI::Texture@ m_texture;
	string m_error;

	void DownloadFromURLAsync()
	{
		auto req = Net::HttpRequest();
		req.Method = Net::HttpMethod::Get;
		req.Url = m_url;
		// Gelbooru's image servers reject requests without a browser-like User-Agent / Referer
		req.Headers['User-Agent'] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Gelbooru Browser For Openplanet/0.1";
		req.Headers['Referer'] = "https://gelbooru.com/";
		if (Setting_VerboseLog) {
			trace("Download image: " + req.Url);
		}
		req.Start();
		while (!req.Finished()) {
			yield();
		}
		int code = req.ResponseCode();
		if (code != 200) {
			m_error = "HTTP " + code;
			warn("Image download failed (" + m_error + "): " + m_url);
			if (Setting_VerboseLog) trace("Response start: " + req.String().SubStr(0, 200));
			return;
		}
		@m_texture = UI::LoadTexture(req.Buffer());
		if (m_texture is null || m_texture.GetSize().x == 0) {
			@m_texture = null;
			m_error = "couldn't decode image";
			warn("Image decode failed (" + req.Buffer().GetSize() + " bytes): " + m_url);
		}
	}
}

namespace Images
{
	dictionary g_cachedImages;

	CachedImage@ FindExisting(const string &in path)
	{
		CachedImage@ ret = null;
		g_cachedImages.Get(path, @ret);
		return ret;
	}

	CachedImage@ CachedFromURL(const string &in path)
	{
		// Return existing image if it already exists
		auto existing = FindExisting(path);
		if (existing !is null) {
			return existing;
		}

		// Create a new cached image object and remember it for future reference
		auto ret = CachedImage();
		ret.m_url = path;
		g_cachedImages.Set(path, @ret);

		// Begin downloading
		startnew(CoroutineFunc(ret.DownloadFromURLAsync));
		return ret;
	}
}