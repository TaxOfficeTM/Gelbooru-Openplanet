/*
 * In-game video player, backed by gbvideo.dll (native/ in this repo: FFmpeg + miniaudio).
 * The video file is downloaded into the plugin's storage folder, the DLL decodes it on its
 * own thread at the size the video is drawn at, and every new frame comes back as a TGA
 * (UI::LoadTexture reads those 3-4x faster than BMPs) that becomes a UI::Texture.
 * Without the DLL, Available() is false and posts keep showing their thumbnail.
 */
namespace Video {
    const string DLL_NAME = "gbvideo.dll";

    Import::Library@ lib;
    bool loadTried = false;
    string loadError = "";
    uint frameCounter = 0; // counts Render calls, to notice players whose tab isn't shown

    Import::Function@ fOpen;
    Import::Function@ fClose;
    Import::Function@ fShutdownAll;
    Import::Function@ fError;
    Import::Function@ fState;
    Import::Function@ fDuration;
    Import::Function@ fPosition;
    Import::Function@ fIsPaused;
    Import::Function@ fPlay;
    Import::Function@ fPause;
    Import::Function@ fSeek;
    Import::Function@ fSetVolume;
    Import::Function@ fSetLoop;
    Import::Function@ fSetOutputSize;
    Import::Function@ fUpdate;
    Import::Function@ fFrameSize;
    Import::Function@ fCopyFrame;

    const int STATE_ERROR = -1;
    const int STATE_LOADING = 0;
    const int STATE_READY = 1;
    const int STATE_ENDED = 2;

    bool Available(){
        if (!loadTried) Load();
        return lib !is null;
    }

    Import::Function@ Fn(const string &in name){
        auto f = lib.GetFunction(name);
        if (f is null && loadError == "") loadError = DLL_NAME + " has no " + name + " export (old build?)";
        return f;
    }

    void Load(){
        loadTried = true;
        string path = Path::Join(Meta::ExecutingPlugin().SourcePath, DLL_NAME);
        if (!IO::FileExists(path)){
            loadError = DLL_NAME + " not found in the plugin folder - build it with native/build.ps1";
            return;
        }
        @lib = Import::GetLibrary(path);
        if (lib is null){
            loadError = "couldn't load " + path;
            warn(loadError);
            return;
        }
        @fOpen = Fn("gbv_open");
        @fClose = Fn("gbv_close");
        @fShutdownAll = Fn("gbv_shutdown_all");
        @fError = Fn("gbv_error");
        @fState = Fn("gbv_state");
        @fDuration = Fn("gbv_duration");
        @fPosition = Fn("gbv_position");
        @fIsPaused = Fn("gbv_is_paused");
        @fPlay = Fn("gbv_play");
        @fPause = Fn("gbv_pause");
        @fSeek = Fn("gbv_seek");
        @fSetVolume = Fn("gbv_set_volume");
        @fSetLoop = Fn("gbv_set_loop");
        @fSetOutputSize = Fn("gbv_set_output_size");
        @fUpdate = Fn("gbv_update");
        @fFrameSize = Fn("gbv_frame_size");
        @fCopyFrame = Fn("gbv_copy_frame");
        if (loadError != ""){
            warn(loadError);
            @lib = null;
            return;
        }
        if (Setting_VerboseLog) trace("Loaded " + path);
    }

    // Stops every decoder thread; must run before the plugin (and so the DLL) goes away
    void ShutdownAll(){
        if (lib !is null) fShutdownAll.Call();
    }

    string CacheFolder(){
        string folder = IO::FromStorageFolder("videos/");
        if (!IO::FolderExists(folder)) IO::CreateFolder(folder);
        return folder;
    }

    // Cache file names a player has open (or is downloading): never deleted, Windows wouldn't allow it anyway
    dictionary inUse;

    string FileName(const string &in path){
        auto parts = path.Replace("\\", "/").Split("/");
        return parts[parts.Length-1];
    }

    bool IsInUse(const string &in path){
        string name = FileName(path);
        if (name.EndsWith(".part")) name = name.SubStr(0, name.Length - 5);
        return inUse.Exists(name);
    }

    bool TryDelete(const string &in path){
        try {
            IO::Delete(path);
            return true;
        } catch {
            warn("Couldn't delete cached video " + path + ": " + getExceptionInfo());
            return false;
        }
    }

    /**
     * Deletes the oldest videos until the cache fits the size limit. Videos open in a tab are kept.
     * Run after every download, so the folder never stays over the limit.
     */
    void TrimCache(){
        auto files = IO::IndexFolder(CacheFolder(), false);
        array<string> deletable;
        array<int64> times;
        uint64 total = 0;
        for (uint i = 0; i < files.Length; i++){
            uint64 size = IO::FileSize(files[i]);
            total += size;
            if (IsInUse(files[i])) continue;
            if (files[i].EndsWith(".part")){
                // A download nothing is waiting for: left over from a crash or an unload mid-download
                if (TryDelete(files[i])) total -= size;
                continue;
            }
            deletable.InsertLast(files[i]);
            times.InsertLast(IO::FileModifiedTime(files[i]));
        }
        uint64 limit = uint64(Setting_VideoCacheMB) * 1024 * 1024;
        while (total > limit && deletable.Length > 0){
            uint oldest = 0;
            for (uint i = 1; i < deletable.Length; i++) if (times[i] < times[oldest]) oldest = i;
            uint64 size = IO::FileSize(deletable[oldest]);
            if (TryDelete(deletable[oldest])) total -= size;
            deletable.RemoveAt(oldest);
            times.RemoveAt(oldest);
        }
        cacheInfoAt = 0;
    }

    // Deletes every cached video except the ones open in a tab
    void ClearCache(){
        auto files = IO::IndexFolder(CacheFolder(), false);
        for (uint i = 0; i < files.Length; i++){
            if (!IsInUse(files[i])) TryDelete(files[i]);
        }
        cacheInfoAt = 0;
    }

    // Cache size for the settings tab, recounted at most once a second
    uint64 cacheBytes = 0;
    uint cacheFiles = 0;
    uint64 cacheInfoAt = 0;

    void RefreshCacheInfo(){
        if (cacheInfoAt != 0 && Time::Now < cacheInfoAt + 1000) return;
        cacheInfoAt = Time::Now;
        cacheBytes = 0;
        cacheFiles = 0;
        auto files = IO::IndexFolder(CacheFolder(), false);
        for (uint i = 0; i < files.Length; i++){
            cacheBytes += IO::FileSize(files[i]);
            if (!files[i].EndsWith(".part")) cacheFiles++;
        }
    }

    string FormatMB(uint64 bytes){
        return Text::Format("%.1f", double(bytes) / (1024.0 * 1024.0)) + " MB";
    }

    string FormatTime(double seconds){
        return Time::Format(int64(Math::Max(0.0, seconds) * 1000), false, true);
    }
}

class VideoPlayer {
    string url;
    string cacheName;
    uint64 handle = 0;
    string status = "Starting...";
    string error = "";
    float progress = -1;       // download progress 0..1, -1 when unknown
    bool closed = false;
    bool markedInUse = false;
    UI::Texture@ texture;
    MemoryBuffer frameBuf;
    bool loop = Setting_VideoLoop;
    uint lastDrawn = 0;
    bool pausedByHiding = false;
    bool scrubbing = false;
    bool resumeAfterScrub = false;
    float scrubPos = 0;
    int sentW = 0, sentH = 0;  // the box frames are decoded to fit, as last sent to the DLL
    int wantW = 0, wantH = 0;  // a different box we're waiting on to settle
    uint64 wantSince = 0;

    VideoPlayer(const string &in url, const string &in cacheName){
        this.url = url;
        this.cacheName = cacheName;
        startnew(CoroutineFunc(this.StartAsync));
    }

    bool IsReady(){ return handle != 0 && error == "" && status == ""; }

    void StartAsync(){
        string path = Video::CacheFolder() + cacheName;
        // Marked for the player's whole life so cache trimming never deletes the file under it
        int64 users = 0;
        Video::inUse.Get(cacheName, users);
        Video::inUse.Set(cacheName, users + 1);
        markedInUse = true;
        if (!IO::FileExists(path)){
            status = "Downloading...";
            string part = path + ".part";
            auto req = Net::HttpRequest();
            req.Method = Net::HttpMethod::Get;
            req.Url = url;
            req.Headers['User-Agent'] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Gelbooru Browser For Openplanet/0.1";
            req.Headers['Referer'] = "https://gelbooru.com/";
            if (Setting_VerboseLog) trace("Download video: " + url);
            req.StartToFile(part);
            while (!req.Finished()){
                if (closed){
                    req.Cancel();
                    while (!req.Finished()) yield();
                    if (IO::FileExists(part)) Video::TryDelete(part);
                    return;
                }
                int64 total = req.ProgressDownloadTotal();
                progress = total > 0 ? float(double(req.ProgressDownload()) / double(total)) : -1;
                yield();
            }
            if (req.ResponseCode() != 200){
                error = "Download failed (HTTP " + req.ResponseCode() + ")";
                warn(error + ": " + url);
                if (IO::FileExists(part)) IO::Delete(part);
                return;
            }
            IO::Move(part, path);
            Video::TrimCache(); // make room for it now rather than at the next start
        }
        if (closed) return;

        status = "Opening...";
        int maxH = Setting_VideoMaxHeight;
        handle = Video::fOpen.CallPointer(path, maxH * 16 / 9, maxH);
        if (handle == 0){
            error = "Couldn't open the video: " + Video::fError.CallString(uint64(0));
            return;
        }
        Video::fSetLoop.Call(handle, loop ? 1 : 0);
        Video::fSetVolume.Call(handle, float(Setting_VideoVolume) / 100.0f);
        int state = Video::fState.CallInt32(handle);
        while (state == Video::STATE_LOADING){
            yield();
            if (closed || handle == 0) return;
            state = Video::fState.CallInt32(handle);
        }
        if (state == Video::STATE_ERROR){
            error = "Couldn't play the video: " + Video::fError.CallString(handle);
            warn(error + " (" + url + ")");
            Close();
            return;
        }
        status = "";
        if (Setting_VideoAutoplay) Video::fPlay.Call(handle);
    }

    void Close(){
        closed = true;
        if (markedInUse){
            markedInUse = false;
            int64 users = 1;
            Video::inUse.Get(cacheName, users);
            if (users <= 1) Video::inUse.Delete(cacheName); else Video::inUse.Set(cacheName, users - 1);
        }
        if (handle != 0 && Video::lib !is null) Video::fClose.Call(handle);
        handle = 0;
        @texture = null;
    }

    bool IsPaused(){ return !IsReady() || Video::fIsPaused.CallInt32(handle) == 1; }
    void Play(){ if (IsReady()) Video::fPlay.Call(handle); }
    void Pause(){ if (IsReady()) Video::fPause.Call(handle); }
    void TogglePause(){ if (IsPaused()) Play(); else Pause(); }
    void Seek(double seconds){ if (IsReady()) Video::fSeek.Call(handle, seconds); }

    // Pauses a playing video whose tab wasn't drawn last frame, and resumes it when it's back
    void CheckHidden(){
        bool hidden = lastDrawn + 1 < Video::frameCounter;
        if (hidden && !pausedByHiding && IsReady() && !IsPaused()){
            Pause();
            pausedByHiding = true;
        }
    }

    /**
     * Has the DLL decode frames at the size they're drawn at (up to the max height setting),
     * so a small tab doesn't pay for 720p frames. Changes under 10% are ignored and a new size
     * must hold for a moment, so dragging the window doesn't resize the decoder every frame.
     */
    void UpdateOutputSize(vec2 size){
        if (handle == 0) return;
        int maxH = Setting_VideoMaxHeight;
        int w = Math::Clamp(int(Math::Ceil(size.x)), 16, maxH * 16 / 9);
        int h = Math::Clamp(int(Math::Ceil(size.y)), 16, maxH);
        if (sentW > 0 && Math::Abs(w - sentW) * 10 <= sentW && Math::Abs(h - sentH) * 10 <= sentH){
            wantW = 0;
            return;
        }
        if (sentW > 0){ // the first size goes out right away, later ones once they've settled
            if (w != wantW || h != wantH){
                wantW = w;
                wantH = h;
                wantSince = Time::Now;
                return;
            }
            if (Time::Now < wantSince + 250) return;
        }
        Video::fSetOutputSize.Call(handle, w, h);
        sentW = w;
        sentH = h;
        wantW = 0;
    }

    // Fetches the frame that's due, if it changed
    void Tick(){
        lastDrawn = Video::frameCounter;
        if (pausedByHiding){
            pausedByHiding = false;
            Play();
        }
        if (!IsReady() || Video::fUpdate.CallInt32(handle) != 1) return;
        int size = Video::fFrameSize.CallInt32(handle);
        if (size <= 0) return;
        if (int(frameBuf.GetSize()) != size) frameBuf.Resize(size);
        if (Video::fCopyFrame.CallInt32(handle, frameBuf, size) != size) return;
        frameBuf.Seek(0);
        auto tex = UI::LoadTexture(frameBuf);
        if (tex !is null && tex.GetSize().x > 0) @texture = tex;
    }

    /**
     * Draws the video (or the thumbnail until the first frame) at this size, then the controls.
     */
    void Render(vec2 size, UI::Texture@ thumbnail){
        UpdateOutputSize(size);
        Tick();
        UI::Texture@ shown = texture !is null ? texture : thumbnail;
        if (shown !is null){
            UI::Image(shown, size);
            if (UI::IsItemClicked()) TogglePause();
        } else {
            UI::Dummy(size);
        }

        if (error != ""){
            UI::TextWrapped("\\$f00" + error);
            return;
        }
        if (status != ""){
            if (progress >= 0) UI::ProgressBar(progress, vec2(size.x, 0), status + " " + int(progress * 100) + "%");
            else UI::Text("\\$888" + status);
            return;
        }
        RenderControls(size.x);
    }

    void RenderControls(float width){
        bool paused = IsPaused();
        if (UI::Button(paused ? Icons::Play : Icons::Pause)) TogglePause();
        UI::SameLine();

        double duration = Video::fDuration.CallDouble(handle);
        float pos = scrubbing ? scrubPos : float(Video::fPosition.CallDouble(handle));
        string label = Video::FormatTime(pos) + " / " + Video::FormatTime(duration);
        UI::SetNextItemWidth(Math::Max(100.0f, width - 290));
        float newPos = UI::SliderFloat("##scrub", pos, 0, float(duration), label, UI::SliderFlags::NoInput);
        if (UI::IsItemActive()){
            // Pause while dragging so every seek shows its frame, then pick up where it was
            if (!scrubbing){
                scrubbing = true;
                resumeAfterScrub = !paused;
                scrubPos = pos;
                Pause();
            }
            if (newPos != scrubPos){
                scrubPos = newPos;
                Seek(newPos);
            }
        } else if (scrubbing){
            scrubbing = false;
            if (resumeAfterScrub) Play();
        }

        UI::SameLine();
        UI::Text(Icons::VolumeUp);
        UI::SameLine();
        UI::SetNextItemWidth(100);
        int volume = UI::SliderInt("##volume", Setting_VideoVolume, 0, 100, "%d%%");
        if (volume != Setting_VideoVolume){
            Setting_VideoVolume = volume; // remembered for the next video
            Video::fSetVolume.Call(handle, float(volume) / 100.0f);
        }

        UI::SameLine();
        bool newLoop = UI::Checkbox(Icons::Repeat + "##loop", loop);
        Tooltip(loop ? "Looping" : "Not looping");
        if (newLoop != loop){
            loop = newLoop;
            Video::fSetLoop.Call(handle, loop ? 1 : 0);
        }
    }
}
