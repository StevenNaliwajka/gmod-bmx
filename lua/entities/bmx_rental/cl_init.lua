include("shared.lua")

--[[--------------------------------------------------------------------------
    entities/bmx_rental/cl_init.lua

    The kiosk, drawn by bmx/cl_kiosk.lua round the machine this entity's model is. Here
    is what an entity has to do for it: say how big it is, have its model built and its
    pictures read before somebody walks up, and clean up after itself.
----------------------------------------------------------------------------]]

function ENT:Initialize()
    local G = BMX.BikeGeo.Kiosk
    self:SetRenderBounds(Vector(G.back - 1, -G.awning.half - 1, G.floor), Vector(G.awning.x + 1, G.awning.half + 1, G.top + 2))
    BMX.Kiosk.LoadPictures()
end

-- Built while nobody is looking at it yet, as the vehicles are (a slice a frame), and asked
-- for every frame after that: a model nothing asks for is let go after five minutes
-- (BM.Sweep), and who rode off and came back would find the plain boxes again.
function ENT:Think()
    local BM = BMX.BikeMesh
    if not BM or not BM.Enabled() then return end
    BM.Background(true)
    BMX.Kiosk.Model()
    BM.Background(false)
end

function ENT:Draw()
    BMX.Kiosk.Draw(self)
end

-- (the plain boxes it was drawn with before the model was built are clientside models)
function ENT:OnRemove()
    for _, m in pairs(self.prims or {}) do
        if m and IsValid(m) then m:Remove() end
    end
    self.prims = nil
end
