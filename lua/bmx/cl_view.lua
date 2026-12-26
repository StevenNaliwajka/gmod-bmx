--[[--------------------------------------------------------------------------
    bmx/cl_view.lua

    The chase camera.

    Three things do most of the work here, and none of them are the camera's
    position:

      * PULLBACK WITH SPEED. The camera drifts back as you accelerate. This is
        the oldest trick in the racing-game book and it is still the strongest
        single cue for speed.
      * FOV WITH SPEED. Same idea from the other direction.
      * VIEW ROLL. A fraction of the bike's actual lean is applied to the view.
        Not all of it: full roll is nauseating and hides the horizon, which is
        the reference a rider judges lean against. A third reads as commitment.

    The camera is an ORBIT driven by the player's eye angles rather than
    something that auto-chases the bike's heading. Auto-chase needs to steal the
    mouse to work, and a camera that fights the player's hand is worse than one
    that simply does what the hand says.
----------------------------------------------------------------------------]]

BMX = BMX or {}

local cv_dist  = CreateClientConVar("bmx_cam_dist",  "115", true, false,
    "Chase camera distance at a standstill.")
local cv_height = CreateClientConVar("bmx_cam_height", "26", true, false,
    "Chase camera height above the bike's origin.")
local cv_roll  = CreateClientConVar("bmx_cam_roll",  "0.34", true, false,
    "Fraction of the bike's lean applied to the view. 0 disables.")
local cv_fp    = CreateClientConVar("bmx_cam_first", "0", true, false,
    "1 for a first-person view from the bars.")
local cv_smooth = CreateClientConVar("bmx_cam_smooth", "1", true, false,
    "1: the chase camera eases after the bike's turns and ramps. 0: it is bolted to the bike.")

local cv_air = CreateClientConVar("bmx_cam_air", "0.6", true, false,
    "Trick camera: how far the chase camera pulls back and widens in the air. 0 disables.")
local cv_body = CreateClientConVar("bmx_cam_body", "0", true, false,
    "1: first person (bmx_cam_first 1) is from the rider's eyes, with your own body drawn. 0: from the bars.")

--------------------------------------------------------------------------
-- THE TRICK CAMERA (G21). In the air the chase camera pulls back and widens
-- its field of view a little, then eases back on landing: it is what makes a
-- Skate or THPS air read, because the whole trick fits in frame.
--
-- CONTINUOUS BY CONSTRUCTION. Nothing here is a switch on "grounded": that
-- flag flickers on a lip or a bump and a camera that jumped with it would
-- shake. Instead an AIRBORNE TIMER decides what the camera WANTS (a short
-- hang time first, so a bump is not an air), and a PHASE moves toward that at
-- a fixed rate, through a smoothstep. The phase can only change by rate*dt a
-- frame, and the smoothstep has zero slope at both ends, so neither the
-- distance nor the field of view has a step at takeoff or landing, at any
-- frame time. tests/test_stance.lua steps it frame by frame and checks.
--------------------------------------------------------------------------
BMX.AirCam = { hang = 0.12, secondsIn = 0.35, secondsOut = 0.6,
               dist = 0.40, fov = 14 }

-- `st` is { t = seconds airborne, phase = 0..1 }; call once a frame.
-- Returns the eased 0..1 blend.
function BMX.AirCamStep(st, grounded, dt)
    local A = BMX.AirCam
    st.t = grounded and 0 or ((st.t or 0) + dt)
    local want = (not grounded and st.t >= A.hang) and 1 or 0
    local ph = st.phase or 0
    local step = dt / (want == 1 and A.secondsIn or A.secondsOut)
    if ph < want then ph = math.min(want, ph + step)
    elseif ph > want then ph = math.max(want, ph - step) end
    st.phase = ph
    return ph * ph * (3 - 2 * ph)
end

-- What the blend adds: a multiplier for the camera distance and degrees of FOV.
-- `amount` is the player's bmx_cam_air (0 = off).
function BMX.AirCamExtras(blend, amount)
    local A = BMX.AirCam
    amount = math.max(0, amount or 0)
    return 1 + A.dist * amount * blend, A.fov * amount * blend
end
local airState = { t = 0, phase = 0 }

-- Smoothed state, so the camera does not snap when speed or geometry changes.
--
-- SEEDED ON MOUNT, not left at zero. The smoothers ease toward their targets,
-- so starting them at 0 meant the first view after getting on a bike had a
-- field of view of a few degrees and a camera inside the rider, zooming out
-- over most of a second. `sBike` is the bike the state belongs to: a different
-- bike (or the first one) starts from its targets rather than easing in.
local sDist, sFov, sRoll = 0, 0, 0
local sBike = nil

-- THE CAMERA'S HEIGHT RIDES ON ITS OWN SPRING. A landing stops the bike in
-- a tick or two, and a camera bolted to it stops just as hard: the jolt is
-- felt through the view more than anywhere. So the view's height follows the
-- bike through a critically damped spring (no overshoot, no bounce) with a
-- short time constant, and a capped lag so it can never lose the bike. A
-- landing then reads as the view dipping and settling, a cushioned one.
local sZ, sZv = nil, 0
local CAM_OMEGA = 16        -- rad/s: about a 60 ms settle
local CAM_MAXLAG = 12       -- units

local function followHeight(target, dt)
    if not sZ then sZ, sZv = target, 0 return target end
    local a = CAM_OMEGA * CAM_OMEGA * (target - sZ) - 2 * CAM_OMEGA * sZv
    sZv = sZv + a * dt
    sZ = sZ + sZv * dt
    if sZ > target + CAM_MAXLAG then sZ, sZv = target + CAM_MAXLAG, 0 end
    if sZ < target - CAM_MAXLAG then sZ, sZv = target - CAM_MAXLAG, 0 end
    return sZ
end
BMX.CameraFollowHeight = followHeight

-- THE CAMERA'S HEADING AND TILT RIDE ON SPRINGS TOO. The view angles the
-- engine hands CalcView are the rider's mouse look COMPOSED WITH THE SEAT, and
-- the seat is bolted to the bike: every degree the bike yaws or pitches went
-- straight into the view, the same frame. A hard turn swung the whole screen
-- at the bike's 120 deg/s, the foot of a ramp tipped it 30 degrees in a few
-- frames, and a rider (2026-10-07, on the cruiser) called it sharp and
-- jolting. So the look is taken out of the seat's frame and put back into a
-- LEVEL frame whose heading follows the seat through a critically damped
-- spring (~0.4 s, never more than CAM_MAXYAWLAG behind), and only CAM_TILT of
-- the bike's pitch, smoothed, is added back so a ramp still reads as a ramp.
-- The mouse is untouched: it moves the view on the frame it moves.
local CAM_TURN = 9            -- rad/s, the heading spring: ~0.4 s to settle
local CAM_MAXYAWLAG = 60      -- degrees the heading may trail the bike
local CAM_TILT = 0.35         -- of the bike's pitch shown
local CAM_TILTRATE = 5        -- 1/s
local sYaw, sYawV, sTilt = nil, 0, 0

local function followYaw(target, dt)
    if not sYaw then sYaw, sYawV = target, 0 return target end
    local d = math.AngleDifference(target, sYaw)
    local a = CAM_TURN * CAM_TURN * d - 2 * CAM_TURN * sYawV
    sYawV = sYawV + a * dt
    sYaw = math.NormalizeAngle(sYaw + sYawV * dt)
    local lag = math.AngleDifference(target, sYaw)
    if lag > CAM_MAXYAWLAG then sYaw = math.NormalizeAngle(target - CAM_MAXYAWLAG) end
    if lag < -CAM_MAXYAWLAG then sYaw = math.NormalizeAngle(target + CAM_MAXYAWLAG) end
    return sYaw
end

-- `angles`, re-expressed: the same look relative to the seat, but in a level
-- frame at the smoothed heading, tilted by the smoothed share of bike pitch.
local function easedAngles(bike, angles, dt)
    local pod = bike.GetPod and bike:GetPod()
    if not IsValid(pod) then return angles end
    local pa = pod:GetAngles()
    local pf, pl, pu = pa:Forward(), -pa:Right(), pa:Up()
    local look = angles:Forward()
    local lx, ly, lz = look:Dot(pf), look:Dot(pl), look:Dot(pu)

    -- The seat's heading in the world, from its forward projected flat; a
    -- seat pointing straight up or down has none, so keep the last one.
    local hf = Vector(pf.x, pf.y, 0)
    local heading = hf:LengthSqr() > 1e-6 and hf:Angle().y or (sYaw or pa.y)
    local yaw = followYaw(heading, dt)

    local _, pitch = BMX.Attitude(bike, vector_up)
    sTilt = sTilt + (math.deg(pitch) - sTilt) * math.min(1, CAM_TILTRATE * dt)

    local fa = Angle(0, yaw, 0)
    local ff, fl, fu = fa:Forward(), -fa:Right(), fa:Up()
    local out = (ff * lx + fl * ly + fu * lz):Angle()
    out.p = math.Clamp(math.NormalizeAngle(out.p) - sTilt * CAM_TILT, -89, 89)
    return out
end
BMX.CameraEasedAngles = easedAngles

local function approach(cur, target, rate)
    return cur + (target - cur) * math.min(1, rate * FrameTime())
end

--------------------------------------------------------------------------
-- Find the bike the local player is riding.
--
-- The pod is PARENTED to the bike, so the parent link is the answer and there
-- is nothing to network. The IsBMX flag on the class is what makes this safe
-- against every other parented seat in every other addon.
--------------------------------------------------------------------------
function BMX.LocalBike(ply)
    -- Not yet a player (the first frames after joining, when HUDShouldDraw already
    -- runs): no bike, rather than an error every call.
    if not IsValid(ply) then return nil end
    local veh = ply:GetVehicle()
    if not IsValid(veh) then return nil end

    local parent = veh:GetParent()
    if IsValid(parent) and parent.IsBMX then return parent end
    return nil
end

-- EVERY BMX ENTITY ON THIS CLIENT, ONE WALK A FRAME. The sound, the motor's note and the
-- grind's sparks each walked the whole entity list for them every frame
-- (ents.FindByClass, all three in the same frame's Think); they share the one list now.
local frameList, frameListAt
function BMX.FrameVehicles()
    local f = FrameNumber and FrameNumber()
    if not f or f ~= frameListAt then frameList, frameListAt = ents.FindByClass("bmx_*"), f end
    return frameList
end

--------------------------------------------------------------------------
-- THE SKATER'S CAMERA. Every vehicle had the chase camera and the inline skates had
-- none: a skater rode in first person with the weapon in hand, the only ride whose own
-- rider could not be seen (the camera sweep, 2026-11-08; docs/goals/G25 had it as "for
-- the next pass"). A skater steers by where they look (DESIGN.md), which is exactly what
-- this orbit does: the mouse turns the view, the skater goes round with it. The same
-- pull-back with speed, height spring, trick camera in the air and wall trace as on a
-- bike; aimed at a standing rider's chest rather than a saddle. bmx_cam_first 1 (or
-- bmx_cam_skates 0) keeps first person.
--------------------------------------------------------------------------
local cv_skates = CreateClientConVar("bmx_cam_skates", "1", true, false,
    "1: on inline skates, the chase camera (as on every vehicle). 0: first person.")
BMX.SkaterCam = { lift = 20 }      -- above bmx_cam_height: a standing rider's chest, not a saddle
local sSkater = nil
function BMX.SkaterView(ply, angles, fov)
    if cv_fp:GetBool() or not cv_skates:GetBool() then sSkater = nil return end
    local vel = ply:GetVelocity()
    local speed = math.sqrt(vel.x * vel.x + vel.y * vel.y)
    local frac = BMX.Ramp(speed, 0, 340)
    local grounded = bit.band(ply:GetNWInt("BMXSkateFlags", 0), BMX.Skates.Flag.ground) ~= 0
    local dt = FrameTime()
    if sSkater ~= ply then
        sSkater = ply
        sZ = nil
        sDist = cv_dist:GetFloat() * (1 + frac * 0.35)
        sFov = fov + frac * 16
        airState.t, airState.phase = 0, 0
    end
    local airBlend = BMX.AirCamStep(airState, grounded, dt)
    local target = ply:GetPos() + Vector(0, 0, cv_height:GetFloat() + BMX.SkaterCam.lift)
    target.z = followHeight(target.z, dt)
    sDist = approach(sDist, cv_dist:GetFloat() * (1 + frac * 0.35), 4)
    sFov = approach(sFov, fov + frac * 16, 4)
    local airDist, airFov = BMX.AirCamExtras(airBlend, cv_air:GetFloat())
    local wanted = target - angles:Forward() * (sDist * airDist)
    local tr = util.TraceHull({
        start = target, endpos = wanted,
        mins = Vector(-8, -8, -8), maxs = Vector(8, 8, 8),
        filter = { ply }, mask = MASK_SOLID_BRUSHONLY,
    })
    return { origin = tr.HitPos, angles = angles, fov = sFov + airFov, drawviewer = true }
end

--------------------------------------------------------------------------
-- ANOTHER ADDON'S CAMERA. Only one CalcView answer is used a frame, and the order the
-- hooks are asked in is a hash walk: a third-person camera addon could take every frame of
-- a ride from this one. Such cameras follow the player's eye, and on a bike the eye rides
-- up the leaning frame: a slalom at 30 fps put the bike back and forth on screen 4.6 times
-- a second, 5.3 px a frame, against none for this camera (tools/bench/camshake, 11-17,
-- after two Workshop players reported "insane camera shake" in third person, one of them
-- with a Roblox-style camera addon). So when a ride's frames are being taken, the other
-- cameras are stepped aside while riding (and only then), once, with a line in chat.
-- bmx_cam_own 0 leaves them alone.
--------------------------------------------------------------------------
local cv_own = CreateClientConVar("bmx_cam_own", "1", true, false,
    "1: while you ride, BMX's camera is used even if another addon's camera would take the frame. 0: leave other camera addons alone.")
local camRanAt, stolenFrames = nil, 0

-- One of BMX's own cameras was asked for this frame. The chase camera, a replay and a filmer
-- camera all say so: the replay and the filmer answer before the chase camera is asked on
-- about half of all clients (a hash walk), and their frames were counted as stolen, so a
-- replay watched from the saddle blamed whatever camera addon was installed.
function BMX.CameraRan() camRanAt = FrameNumber and FrameNumber() or nil end

local stepped = setmetatable({}, { __mode = "k" })
BMX.CameraSteppedAside = BMX.CameraSteppedAside or {}

-- Riding where this camera answers: the rider of a BMX vehicle (not a passenger).
function BMX.CameraOwnsRide(ply)
    local bike = BMX.LocalBike(ply)
    if not bike then return false end
    if BMX.IsPassenger and BMX.IsPassenger(ply) then return false end
    return true
end

-- Wrap every other CalcView hook so it answers nothing while its player rides here.
-- Returns the names newly wrapped.
function BMX.CameraTakeOver()
    local names = {}
    local t = hook.GetTable().CalcView or {}
    local todo = {}
    for id, fn in pairs(t) do
        -- BMX's own views (replay, filmer, ...) hand over to the chase camera themselves.
        local ours = isstring(id) and id:sub(1, 4) == "BMX."
        -- A hook of an entity or panel that is gone: the game drops it at its next call, and
        -- hook.Add refuses the id.
        local gone = not isstring(id) and not IsValid(id)
        if not ours and not gone and isfunction(fn) and not stepped[fn] then todo[#todo + 1] = { id, fn } end
    end
    for _, e in ipairs(todo) do
        local id, orig = e[1], e[2]
        local w
        if isstring(id) then
            w = function(ply, ...)
                if cv_own:GetBool() and IsValid(ply) and BMX.CameraOwnsRide(ply) then return nil end
                return orig(ply, ...)
            end
        else
            -- Added with an entity or panel as its id: the game calls it as that object's
            -- method, the object first and the player second. And no hook outlives its object.
            w = function(obj, ply, ...)
                if not IsValid(obj) then hook.Remove("CalcView", id) return nil end
                if cv_own:GetBool() and IsValid(ply) and BMX.CameraOwnsRide(ply) then return nil end
                return orig(obj, ply, ...)
            end
        end
        stepped[w] = true
        hook.Add("CalcView", id, w)
        names[#names + 1] = tostring(id)
        if not table.HasValue(BMX.CameraSteppedAside, tostring(id)) then
            BMX.CameraSteppedAside[#BMX.CameraSteppedAside + 1] = tostring(id)
        end
    end
    return names
end

-- After each frame is drawn: did a BMX camera answer it? Three ridden frames in a row
-- that it did not are another addon's.
hook.Add("PostRender", "BMX.CameraOwn", function()
    local ply = LocalPlayer()
    if not (IsValid(ply) and BMX.CameraOwnsRide(ply)) or not cv_own:GetBool() then stolenFrames = 0 return end
    local f = FrameNumber()
    if camRanAt == f then stolenFrames = 0 return end
    stolenFrames = stolenFrames + 1
    if stolenFrames < 3 then return end
    stolenFrames = 0
    local names = BMX.CameraTakeOver()
    if #names > 0 and chat and chat.AddText then
        chat.AddText(Color(255, 170, 60), "[BMX] ", color_white,
            BMX.L("Another addon's camera (%s) was taking over while you ride, " ..
            "and a camera that follows your eye shakes on a leaning bike. BMX's camera is used while riding now; " ..
            "bmx_cam_own 0 gives it back.", table.concat(names, ", ")))
    end
end)

--------------------------------------------------------------------------
-- THE BODY IN FIRST PERSON (bmx_cam_body; GitHub issue #1, 2026-11-07: "would be good to
-- see [the animations] in first person! If I use a true first person view mod it just
-- removes the head or camera just isn't located where it should be").
--
-- WHERE THE EYES ARE is read off the rider AS BMX POSED THEM. A bone moved stays moved,
-- so at CalcView the skeleton wears the pose BMX.PoseRider gave it last frame, on the
-- player where they are now: it is set up then and the "eyes" attachment read (the head
-- bone and a fixed step forward and up, on a model without one), and kept IN THE BIKE'S
-- FRAME. The camera is the bike's transform this frame times that offset: a lean, a flip
-- or a tailwhip carries the eyes round with the bike exactly, and only the offset itself
-- (pedalling, a tuck, a trick's body move) is a frame old, which is slow next to the bike.
-- Read at CalcView rather than in PrePlayerDraw because another addon's PrePlayerDraw can
-- keep ours from running (cl_rider.lua, BMX.RiderHookCheck); CalcView is ours alone while
-- riding (bmx_cam_own). The engine's own eye (where a
-- full-body addon puts its camera) is the pod's, which knows nothing of the pose: that is
-- the "camera just isn't located where it should be".
--
-- NO SHAKE. The IK settles a little differently every frame and a camera bolted to a head
-- shows every unit of it. The offset follows its samples through a critically damped
-- spring, solved exactly (so a 20 fps frame cannot overshoot it, where a stepped spring
-- would), with a capped lag so it cannot lose the head. The view's ANGLES are exactly the
-- bars view's (the eased level frame and a share of the lean, bmx_cam_roll): through a
-- flip the eyes go round with the bike and the horizon stays where the bars view keeps it.
--
-- THE HEAD is scaled to nothing for the one draw that IS this view (the main view, drawn
-- from the camera this hook returned), and put back straight after it (PostPlayerDraw). A
-- mirror, a water reflection, a filmer's screen or another player's client draws it whole:
-- a client-side bone scale is never networked, and it is never left on between draws.
-- (It rides on cl_rider.lua's PrePlayerDraw: an addon whose PrePlayerDraw returns first
-- keeps it from running, and the head then shows in this view. A PostPlayerDraw kept from
-- running is caught at the next PrePlayerDraw, which puts the scale back first.)
--------------------------------------------------------------------------
local HEAD_BONE = "ValveBiped.Bip01_Head1"
local HEAD_TO_EYES = Vector(3.5, 0, 4)       -- bike frame: head bone -> eyes, no "eyes" attachment
local HEAD_GONE = 0.01                        -- the head's scale while hidden
local BODY_OMEGA = 14                         -- rad/s: the eyes' spring, ~70 ms
local BODY_MAXLAG = 6                         -- units the smoothed eyes may trail the pose

-- OTHER FULL-BODY FIRST-PERSON ADDONS. The one in the issue, Workshop 3631134032 "[FPV
-- System] - True Full Body View", is client-side, has its own CalcView (stepped aside while
-- riding by bmx_cam_own, above, like any other camera: on a leaning bike an eye-follow camera
-- shakes) and hides the head; its console variables are fpv_enabled and fpv_* (its Workshop
-- page; the source itself is not published outside Steam, so its hook names are not known
-- here and nothing hangs on them). What BMX does about such an addon is GENERIC, not
-- per-addon: (1) its camera steps aside while riding (bmx_cam_own), (2) a head another addon
-- left scaled away is put back for every draw of a BMX camera that is not this one (the
-- chase camera, cinematic, skates, a mirror; and back to theirs afterwards), so the rider
-- is never headless in third person, and (3) when one is ON, BMX's first person is this
-- body view even with bmx_cam_body 0: a player who installed one wants to see their body,
-- and the bars view would put the camera inside it. Detection is by convar only, and only
-- for addons whose names are known for certain; add a row for another.
BMX.BodyViewAddons = BMX.BodyViewAddons or {
    { name = "FPV System (True Full Body View)", on = function()
        local cv = GetConVar("fpv_enabled")
        return cv ~= nil and cv:GetBool()
    end },
}
-- The name of a full-body first-person addon that is on, or nil.
function BMX.BodyViewAddon()
    for _, a in ipairs(BMX.BodyViewAddons) do
        local ok, on = pcall(a.on)
        if ok and on then return a.name end
    end
end
-- First person is from the eyes, the body drawn: bmx_cam_body, or an addon above is on.
function BMX.BodyViewOn()
    return cv_body:GetBool() or BMX.BodyViewAddon() ~= nil
end

-- THE LEAN'S SHARE OF THE VIEW, THROUGH A FLIP. The view rolls with a share of the
-- bike's lean (bmx_cam_roll), and the lean is read about the bike's forward axis: past
-- vertical in a backflip that reading jumps from 0 to 180 degrees, and a view taking a
-- third of it lurched 60 degrees at the top of every flip. The share fades out as the bike
-- goes past any real lean (its up within 53 degrees of the world's: whole; past 78: none),
-- so a carve rolls the view as it always did and a flip or a flair rolls it not at all.
function BMX.BodyRollShare(up)
    local t = math.Clamp((up.z - 0.2) / 0.4, 0, 1)
    return t * t * (3 - 2 * t)
end
local sBodyRoll = nil

local function frameNow() return FrameNumber and FrameNumber() end
-- What the BMX camera answered this frame: nil, "body", or "other" (any other BMX view).
local viewFrame, viewMode, viewOrigin = nil, nil, nil
local eyeBike, eyeTarget, eyeLoc, eyeVel = nil, nil, nil, nil
local held = nil            -- { ply, bone, scale }: a head scale changed for one draw

local function headHidden(s) return s ~= nil and math.min(s.x, s.y, s.z) < 0.1 end

-- Where the rider's eyes are, in the bike's frame, as the skeleton is posed now. A head
-- that is scaled away (ours or another addon's) is lifted for the read: an attachment on
-- the head bone is scaled with it, and the eyes would sink into the neck.
local function sampleEyes(ply, bike)
    local hb = ply:LookupBone(HEAD_BONE)
    local was = hb and ply.GetManipulateBoneScale and ply:GetManipulateBoneScale(hb)
    local lift = headHidden(was)
    if lift then ply:ManipulateBoneScale(hb, Vector(1, 1, 1)) end
    ply:InvalidateBoneCache()
    ply:SetupBones()
    local pos
    local att = ply.LookupAttachment and ply:LookupAttachment("eyes")
    if att and att > 0 then
        local a = ply:GetAttachment(att)
        pos = a and a.Pos and bike:WorldToLocal(a.Pos)
    end
    if not pos and hb then
        local m = ply:GetBoneMatrix(hb)
        if m then pos = bike:WorldToLocal(m:GetTranslation()) + HEAD_TO_EYES end
    end
    if lift then
        ply:ManipulateBoneScale(hb, was)
        ply:InvalidateBoneCache()
    end
    return pos
end
BMX.BodyEyesSample = sampleEyes

-- The exact critically damped step of one axis: offset e from the target, velocity v.
local function crit(e, v, w, dt)
    local k = math.exp(-w * dt)
    local c = v + w * e
    return (e + c * dt) * k, (v - w * c * dt) * k
end

-- The camera's origin: the sampled eyes, smoothed in the bike's frame, put on the bike.
local function bodyEyes(ply, bike, dt)
    if eyeBike ~= bike then eyeBike, eyeTarget, eyeLoc, eyeVel = bike, nil, nil, nil end
    eyeTarget = sampleEyes(ply, bike) or eyeTarget
    if not eyeTarget then return bike:LocalToWorld(Vector(6, 0, 40)) end    -- no skeleton: the bars
    if not eyeLoc then
        eyeLoc, eyeVel = Vector(eyeTarget.x, eyeTarget.y, eyeTarget.z), Vector(0, 0, 0)
    else
        local x, vx = crit(eyeLoc.x - eyeTarget.x, eyeVel.x, BODY_OMEGA, dt)
        local y, vy = crit(eyeLoc.y - eyeTarget.y, eyeVel.y, BODY_OMEGA, dt)
        local z, vz = crit(eyeLoc.z - eyeTarget.z, eyeVel.z, BODY_OMEGA, dt)
        local off = Vector(x, y, z)
        local len = off:Length()
        if len > BODY_MAXLAG then off = off * (BODY_MAXLAG / len); vx, vy, vz = 0, 0, 0 end
        eyeLoc = eyeTarget + off
        eyeVel = Vector(vx, vy, vz)
    end
    return bike:LocalToWorld(eyeLoc)
end

local function putBack()
    if not held then return end
    local h = held
    held = nil
    if IsValid(h[1]) then
        h[1]:ManipulateBoneScale(h[2], h[3])
        h[1]:InvalidateBoneCache()
    end
end

-- Before the local player is drawn (cl_rider.lua's PrePlayerDraw, after the pose).
-- Only while a BMX camera answered this frame: otherwise the view is someone else's
-- (a passenger's free look, another addon's camera with bmx_cam_own 0) and so is the head.
function BMX.BodyViewPreDraw(ply)
    putBack()           -- a PostPlayerDraw another addon's hook kept from running
    if not (IsValid(ply) and ply == LocalPlayer()) or not viewMode or viewFrame ~= frameNow() then return end
    if not ply.ManipulateBoneScale then return end
    local hb = ply:LookupBone(HEAD_BONE)
    if not hb then return end
    local was = ply:GetManipulateBoneScale(hb)
    local main = viewMode == "body" and viewOrigin and EyePos():DistToSqr(viewOrigin) < 1
    if main then
        held = { ply, hb, was }
        ply:ManipulateBoneScale(hb, Vector(HEAD_GONE, HEAD_GONE, HEAD_GONE))
        ply:InvalidateBoneCache()
    elseif headHidden(was) then
        -- Seen from outside (third person, a mirror) with the head scaled away by
        -- another addon's first-person view: whole for this draw, theirs again after.
        held = { ply, hb, was }
        ply:ManipulateBoneScale(hb, Vector(1, 1, 1))
        ply:InvalidateBoneCache()
    end
end

function BMX.BodyViewPostDraw(ply)
    if held and held[1] == ply then putBack() end
end

local chaseView
hook.Add("CalcView", "BMX.ChaseCam", function(ply, origin, angles, fov)
    BMX.CameraRan()
    viewMode = nil
    local view = chaseView(ply, origin, angles, fov)
    viewFrame = frameNow()
    if view then
        viewMode = viewMode or "other"
        viewOrigin = view.origin
    end
    if viewMode ~= "body" then eyeBike, sBodyRoll = nil, nil end      -- back in: from the pose, not eased in
    return view
end)

chaseView = function(ply, origin, angles, fov)
    -- A replay (cl_replay.lua) or a filmer camera (cl_filmer.lua) owns the view.
    if BMX.ReplayActive and BMX.ReplayActive() then return end
    if BMX.FilmerViewing and BMX.FilmerViewing() then return end

    -- Thrown off in cinematic mode: keep filming, now the crash ragdoll.
    local rag = BMX.CinematicTumbling and BMX.CinematicTumbling(ply)
    if rag and BMX.CinematicActive(ply) then
        return BMX.CinematicTumbleView(rag, FrameTime(), CurTime())
    end

    local bike = BMX.LocalBike(ply)
    if not bike then
        sBike = nil
        -- ON SKATES (worn, no vehicle): the same chase camera, round the skater.
        local S = BMX.Skates
        if S and S.ClientWearing and S.ClientWearing(ply) and ply:Alive() and not ply:InVehicle() then
            return BMX.SkaterView(ply, angles, fov)
        end
        sSkater = nil
        return
    end

    -- A PASSENGER LOOKS WHERE THEY LIKE (G11): the view is the pod's own, which is
    -- free look and the mouse, and is what a camera person wants (G28).
    if BMX.IsPassenger and BMX.IsPassenger(ply) then sBike = nil return end

    -- Cinematic mode (cl_cinematic.lua, L) takes the whole view.
    if BMX.CinematicActive and BMX.CinematicActive(ply) then
        sBike = nil
        return BMX.CinematicView(bike, FrameTime(), CurTime())
    end

    local speed = bike:GetSpeedUPS()
    local frac  = BMX.Ramp(speed, 0, 340)      -- 340 u/s is about top speed

    local roll = select(1, BMX.Attitude(bike, vector_up))

    if sBike ~= bike then
        sBike = bike
        sZ = nil
        sDist = cv_dist:GetFloat() * (1 + frac * 0.35)
        sFov  = fov + frac * 16
        sRoll = math.deg(roll) * cv_roll:GetFloat()
        sBodyRoll = nil
        sYaw, sYawV, sTilt = nil, 0, 0
        airState.t, airState.phase = 0, 0
    end
    local airBlend = BMX.AirCamStep(airState, bike:GetGrounded(), FrameTime())

    if cv_smooth:GetBool() then angles = easedAngles(bike, angles, FrameTime()) end

    ----------------------------------------------------------------------
    -- Lean
    ----------------------------------------------------------------------
    sRoll = approach(sRoll, math.deg(roll) * cv_roll:GetFloat(), 9)

    ----------------------------------------------------------------------
    -- First person, from roughly where the bars are.
    ----------------------------------------------------------------------
    if cv_fp:GetBool() then
        -- From the rider's eyes, the body drawn (bmx_cam_body, above).
        if BMX.BodyViewOn() then
            viewMode = "body"
            local target = math.deg(roll) * cv_roll:GetFloat() * BMX.BodyRollShare(bike:GetUp())
            sBodyRoll = sBodyRoll and approach(sBodyRoll, target, 9) or target
            return {
                origin = bodyEyes(ply, bike, FrameTime()),
                angles = Angle(angles.p, angles.y, sBodyRoll),
                fov    = fov + frac * 12,
                drawviewer = true,
            }
        end
        local view = {
            origin = bike:LocalToWorld(Vector(6, 0, 40)),
            angles = Angle(angles.p, angles.y, sRoll),
            fov    = fov + frac * 12,
            drawviewer = false,
        }
        return view
    end

    ----------------------------------------------------------------------
    -- Chase
    ----------------------------------------------------------------------
    -- STRAIGHT UP from the bike, in the world: not up the bike's own axis.
    -- The camera looks over a rider, not along a mast bolted to the frame;
    -- aimed up the frame, every degree of lean swung the view sideways (17.8
    -- units of sway for a bike rocking +-20 degrees), and a calm ride felt
    -- like a boat. tests/test_client.lua, "calm camera".
    local target = bike:GetPos() + Vector(0, 0, cv_height:GetFloat())
    target.z = followHeight(target.z, FrameTime())
    sDist = approach(sDist, cv_dist:GetFloat() * (1 + frac * 0.35), 4)
    sFov  = approach(sFov,  fov + frac * 16, 4)

    -- The trick camera's share, on top of the smoothed speed pull-back.
    local airDist, airFov = BMX.AirCamExtras(airBlend, cv_air:GetFloat())
    local wanted = target - angles:Forward() * (sDist * airDist)

    -- Keep the camera out of the world. A hull trace rather than a line, so it
    -- does not squeeze through a doorframe and end up inside a wall.
    local tr = util.TraceHull({
        start  = target,
        endpos = wanted,
        mins   = Vector(-8, -8, -8),
        maxs   = Vector( 8,  8,  8),
        filter = { bike, ply, bike:GetPod() },
        mask   = MASK_SOLID_BRUSHONLY,
    })

    return {
        origin = tr.HitPos,
        angles = Angle(angles.p, angles.y, sRoll),
        fov    = sFov + airFov,
        drawviewer = true,
    }
end

--------------------------------------------------------------------------
-- Let the rider look freely. Without this the pod clamps the view to a cone
-- around the seat's forward, which makes a chase camera useless.
--
-- The pod is also created with limitview 0 server-side; this is the client half
-- of the same statement, and both are needed.
--------------------------------------------------------------------------
hook.Add("CalcVehicleView", "BMX.FreeLook", function(veh, ply, view)
    local parent = veh:GetParent()
    if IsValid(parent) and parent.IsBMX then
        return view
    end
end)

--------------------------------------------------------------------------
-- Hide the viewmodel/crosshair while riding: there is no weapon in play and a
-- crosshair over a chase camera is just noise.
--------------------------------------------------------------------------
hook.Add("HUDShouldDraw", "BMX.HideCrosshair", function(name)
    if name == "CHudCrosshair" and (BMX.LocalBike(LocalPlayer()) or BMX.SkaterCamOn()) then
        return false
    end
end)

-- The skater's chase camera is on (BMX.SkaterView): the crosshair, in the middle of the
-- screen, would sit on the skater's back.
function BMX.SkaterCamOn() return sSkater ~= nil and sSkater == LocalPlayer() end
