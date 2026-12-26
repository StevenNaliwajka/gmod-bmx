include("shared.lua")

-- The shape arrives with the first snapshot, which may be after Initialize:
-- build the client's collision as soon as it is known, and the mesh with it, so the
-- first frame that draws it has nothing to make (cl_park.lua keeps one a kind).
local function build(self)
    if self:BuildPhysics() and Mesh and BMX.Park.MeshFor then
        BMX.Park.MeshFor(self:GetShape(), self:GetParams())
    end
end
function ENT:Initialize() build(self) end
function ENT:Think()
    if not self._built then build(self) end
end

-- cl_park.lua owns the meshes: one per distinct piece, shared by all of them.
function ENT:Draw()
    if BMX.Park and BMX.Park.Draw then BMX.Park.Draw(self) end
end
