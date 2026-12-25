<p align="center">
  <img src="assets/icon.png" width="120" alt="LinkUp Logo">
</p>
<p align="center">
  <strong>LinkUp</strong> – A modern Flutter-based AI-powered online video sharing social networking app.
</p>

## 🚀 Features

- 📹 Upload and share short videos
- 🎬 Video compression before upload
- 🖼️ Automatic video thumbnails
- ▶️ Built-in video player
- 🔗 Share videos externally
- 🔐 Supabase authentication & database
- 📊 Ad integration with Google Mobile Ads
- 🌐 External link launching
- 🎨 Custom fonts with Google Fonts
- ⚡ State management with GetX
- 🤖 Integration with ml-powered chatbot
---

## 🛠️ Tech Stack

| Technology            | Usage                             |
| --------------------- | --------------------------------- |
| **Flutter**           | Cross-platform mobile development |
| **Supabase**          | Backend (Auth, Database, Storage) |
| **GetX**              | State management                  |
| **Dio**               | HTTP networking                   |
| **Google Mobile Ads** | Monetization                      |
| **Video Player**      | Video playback                    |
| **Video Compress**    | Video optimization                |
| **Image Picker**      | Media selection                   |

---

## 📦 Dependencies

Main packages used in the project:

- `supabase_flutter`
- `get`
- `dio`
- `image_picker`
- `video_player`
- `video_compress`
- `video_thumbnail`
- `share_plus`
- `google_mobile_ads`
- `google_fonts`
- `font_awesome_flutter`
- `url_launcher`

---

## 📷 Screenshots

| Screenshot | Screen | What it shows |
| --- | --- | --- |
| <img src="screenshots/Screenshot%202026-12-04%20232926.png" width="160" alt="LinkUp app icon splash screen"> | Launch splash | The LinkUp app icon while the app starts. |
| <img src="screenshots/Screenshot%202026-12-04%20233013.png" width="160" alt="LinkUp branded loading screen"> | Welcome screen | LinkUp branding and the “Create · Watch · Earn” tagline. |
| <img src="screenshots/Screenshot%202026-12-04%20233031.png" width="160" alt="Sign in screen"> | Sign in | Email and password sign-in, password recovery, and Google or Facebook options. |
| <img src="screenshots/Screenshot%202026-12-04%20233139.png" width="160" alt="Create account screen"> | Create account | New account registration with profile photo selection and policy links. |
| <img src="screenshots/Screenshot%202026-12-04%20233313.png" width="160" alt="For You video feed"> | For You feed | Browse short videos, follow creators, and like, comment, share, or save posts. |
| <img src="screenshots/Screenshot%202026-12-04%20233346.png" width="160" alt="Status feed"> | Status feed | View friends’ text and image updates. |
| <img src="screenshots/Screenshot%202026-12-04%20233406.png" width="160" alt="Discover creator search"> | Discover | Search for and find creators in the community. |
| <img src="screenshots/Screenshot%202026-12-04%20233426.png" width="160" alt="Video sharing and live streaming screen"> | Share a video | Start a live stream or select, record, and upload a video. |
| <img src="screenshots/Screenshot%202026-12-04%20233445.png" width="160" alt="Following feed empty state"> | Following feed | A helpful empty state with shortcuts to discover videos and creators. |
| <img src="screenshots/Screenshot%202026-12-04%20233501.png" width="160" alt="Downloads screen empty state"> | Downloads | Saved videos for offline viewing, with guidance when none are saved yet. |
| <img src="screenshots/Screenshot%202026-12-04%20233533.png" width="160" alt="Creator profile and invite screen"> | Creator profile | View creator stats, share an invite, and access wallet and account tools. |
| <img src="screenshots/Screenshot%202026-12-04%20233547.png" width="160" alt="About LinkUp screen"> | About LinkUp | App information, version, Terms of Service, and Privacy Policy. |

---

## ⚙️ Environment Setup

Create a `.env` file in the root directory:

```env
SUPABASE_URL=your_supabase_url
SUPABASE_ANON_KEY=your_supabase_anon_key
```

Generate the mobile configuration after editing `.env`. The build bundles the
generated allowlisted asset. Cloudinary credentials, Cloudflare tokens, and
admin passwords belong outside the mobile bundle.

```bash
dart tool/prepare_client_config.dart
```

### Supabase deployment for login, upload, live video, and support

- Enable Google and Facebook in Supabase Auth. Keep the hosted Site URL (the
  Netlify website) as-is, and add the exact mobile callback
  `linkup://auth-callback/` under Auth → URL Configuration → Redirect URLs.
  If this URL is missing from the allowlist, Supabase falls back to the Site
  URL, which opens the Netlify site after Google login. The same allowlist URL
  is recorded in `supabase/config.toml`; after linking the CLI to the project,
  review it with `supabase config diff` and apply it with `supabase config push`.
  Register the Supabase callback shown in each provider configuration as the
  redirect URI in its Google or Meta developer dashboard. That provider
  callback is different from `linkup://auth-callback/`.
- Apply all checked-in migrations with `supabase db push` after the existing
  application schema. They create the live catalog and support inbox policies,
  and add `public.videos` to Supabase Realtime so connected For You feeds
  show new uploads at the top. Pull-to-refresh reshuffles the For You feed;
  after a user publishes a video, their new upload is placed first once.
  In Supabase Auth, grant support agents the `admin` role through
  `app_metadata.role`. Agents with an existing session should sign in again
  after their role changes.
- Set `CLOUDINARY_URL` as a Supabase Edge Function secret for signed video
  uploads. Live streams use Go Fiber for WebRTC signaling, not Cloudflare
  Stream. Set `CLOUDFLARE_ACCOUNT_ID` and `CLOUDFLARE_API_TOKEN` for LinkUp
  image generation, which needs Workers AI access and accepts a separate
  `CLOUDFLARE_AI_API_TOKEN` secret.
- Deploy `sign-cloudinary-upload`, `publish-video`, `create-live-stream`,
  `activate-live-stream`, `end-live-stream`, and `generate-linkup-image`
  with the checked-in function configuration. Each handler verifies the caller
  with Supabase Auth.
- On Android, a video exported from Flow opens in Upload when the in-app import
  succeeds. For browser-based Flow sessions, use Download → MP4, then share
  that file to LinkUp or pick it with the folder button on the Flow screen.

---

## ▶️ Getting Started

### 1️⃣ Clone the repository

```bash
git clone https://github.com/San2021331091/LinkUp.git
cd LinkUp
```

### 2️⃣ Install dependencies

```bash
flutter pub get
```

### 3️⃣ Run the app

```bash
flutter run
```

---

## 🔧 Build APK

```bash
flutter build apk --release
```

---



# 📘LinkUp admin panel

A simple admin panel built with **AdminJS**, **Express**, and **Sequelize**, connected to a **Supabase Postgres** database.

---

## 🚀 Features

* 🔐 Admin authentication (session-based)
* 📊 Custom dashboard component
* 👤 User management
* 🎬 Video management
* 💰 Member earnings tracking
* 🎨 Custom branding (logo + theme colors)
* ⚡ Hot reload in development

---

## 📦 Tech Stack

* Node.js (v20+)
* Express
* AdminJS
* Sequelize
* Supabase (PostgreSQL)

---

## 📁 Project Structure

```
.
├── components/        # Custom AdminJS components (dashboard, login)
├── models/            # Sequelize models
├── db.js              # Database connection
├── index.js           # Main server entry
├── bundle.js          # AdminJS bundler
├── .env               # Environment variables
└── package.json
```

---

## ⚙️ Installation

```bash
npm install
```
---

## 🔑 Environment Variables

Create a `.env` file in the root:

```env
PORT=3000

# Admin login
USER_EMAIL=admin@example.com
USER_PASSWORD=securepassword

# Session
SESSION_SECRET=supersecret

# Database (Supabase)
DATABASE_URL = Your supabase postgres url

---

## ▶️ Running the App

### Development

```bash
npm run dev
```

### Production

```bash
npm run build
npm start
```

---

## 🌐 Access Admin Panel

```
http://localhost:PORT/admin
```

Login using credentials from `.env`.

---

## 🧩 Admin Resources

### Users

* Manage user profiles
* Social links & followers

### Videos

* Manage uploaded videos
* Track likes/comments

### Member Earnings

* Track earnings per video/user

---



### Custom Components

* Dashboard: `components/dashboard`
* Login page: `components/login`

---



## 🛠 Scripts

```bash
npm run dev     # Run with watcher
npm start       # Start production server
npm run build   # Bundle AdminJS
```

[Admin Panel Link](https://linkup-admin.onrender.com/admin)

---
## 💰 User Earnings Dashboard (Go Backend)

This project includes a lightweight **Go based real backend service** to fetch and display user earnings from Supabase.

### ✨ Features

- 📊 Fetch user earnings per video
- ❤️ Earnings from likes
- 💬 Earnings from comments
- 🧾 Total earnings calculation
- 🖼️ Video thumbnail + title display
- 👤 User profile info included
- ⚡ Fast REST API using Go

---

## 🔗 API Endpoint

```
GET /user_earning?user_id=YOUR_USER_ID
```

---

## 🖥️ Dashboard UI

The Go server renders an HTML dashboard:

```
/templates/user_earning.html
```

It shows:

- 🎬 Video preview (thumbnail)
- 🎵 Video title
- 💰 Earnings breakdown
- 📅 Last updated time
- 👤 User info

---

## ⚙️ Run Go Server

### 1️⃣ Install Go

Make sure Go is installed:

```
go version
```

---

### 2️⃣ Run Server

```bash
go run main.go
```

---

### 3️⃣ Open in Browser

```
http://localhost:8500/user_earning?user_id=YOUR_USER_ID
```

---

## 🔐 Environment Variables

Update your Go file:

```go
const supabaseURL = "your supabase url"
const supabaseKey = "your supabase anon key"
```

---



## 🧠 How It Works

- Go server calls **Supabase REST API**
- Joins:
  - `member_earnings`
  - `videos`
  - `users`

- Uses custom JSON parsing for flexible responses
- Renders data using Go templates

---

[User Earning Dashboard Link](https://go-user-earning.onrender.com/)
---

## 🤝 Contributing

Contributions, issues, and feature requests are welcome.

---

## 📄 License

This project is licensed under the **MIT License**.

---

## 📥 Download

- [Download APK file](https://drive.google.com/file/d/1paIyxOQAEe8Gwpt2V3ZIsGk2S5lCbKFv/view?usp=sharing)

---

## ☁️ Backend: Hono API on Cloudflare Workers (2026-12-24)

Supabase Edge Functions are replaced by the Hono REST API in `api/`
(deployed to Cloudflare Workers). Supabase remains for Auth, database,
realtime, and RLS. Live-stream WebRTC signaling runs in the Worker
(Durable Object per room), so the separate Go signaling service and
`LIVE_SIGNALING_URL` are no longer needed. Workers AI generates
profile/status images through the `AI` binding.

Deploy (see `api/README.md` for the full secret list):

```powershell
cd E:\LinkUp\api
npm install
npm run check
npx wrangler secret put SUPABASE_URL
# ... set the remaining secrets listed in api/README.md
npm run deploy
```

Then set `LINKUP_API_URL=https://linkup-api.<account>.workers.dev` in
the root `.env`, run `dart run tool/prepare_client_config.dart`, and
rebuild the app. Server secrets (OpenRouter, Tavily, Cloudinary,
Firebase, service role) live only on the Worker, never in the app.

Feed/recommendation: For You is ranked by freshness, engagement,
views, following, and liked creator/hashtag affinity
(`lib/services/recommendation_service.dart`); new videos never
auto-refresh the feed (refresh-button badge instead), post dates are
shown, and sharing sends a LinkUp deep link (`linkup://video/<id>`),
never the Cloudinary URL. Interaction logging plus the offline
PyTorch training pipeline live in `recommendation/`.
