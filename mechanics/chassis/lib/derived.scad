// short names used inside the code, for the readable settings in layout.scad
wb = wheelbase;
x_f = front_axle_x;
track_r = rear_track;
track_f = front_track;
y_kp = kingpin_y;
D_r = rear_wheel_d;
w_r = rear_wheel_w;
D_f = front_wheel_d;
w_f = front_wheel_w;
tyre_t = tyre_thickness;
hub_ext_r = rear_hub_extension;
axle_d = rear_axle_d;
brg_r = rear_bearing;
brg_f = front_bearing;
brg_clr = bearing_clearance;
y_spur = spur_y;
z_spur = spur_teeth;
gear_m = gear_module;
mesh = gear_centre_distance;
mang = motor_angle;
motor_holes = motor_hole_spacing;
motor_screw = motor_screw_hole;
mesh_adj = mesh_slot;
x_servo = servo_x;
y_servo = servo_y;
r_horn = horn_radius;
servo_gap = servo_fan_gap;
arm = steering_arm;
link_pin = ball_link_pin;
cam_tilt = camera_tilt;
cam_z = camera_height;
x_cam = camera_x;
skirt_w = skirt_width;
skirt_gap = skirt_ground_gap;
skirt_t = skirt_wall;
fan_d = fan_diameter;
fan_h = fan_length;
fan_esc = fan_esc_size;
pz0 = base_height;
plate_t = plate_thickness;
rim_h = rim_depth;
rim_w = rim_width;
corner_r = corner_radius;
cell_face = hex_size;
wall_face = hex_wall;
min_open = hex_min_open;
floor_t = pocket_floor;
boss_d = boss_diameter;
insert_d = insert_hole;
insert_l = insert_length;
m3_clear = m3_hole;
head_d = screw_head_d;
foot_t = foot_thickness;
bat = battery_size;
bat_gap = battery_gap;
pcb_x0 = pcb_rear_x;
pcb_lift = pcb_spacer_height;

// ---------- positions worked out from the settings ----------
x_r    = x_f - wb;                                     // rear axle
skirt_l  = skirt_front_x - (x_r + skirt_rear);         // skirt length and centre
skirt_cx = (skirt_front_x + x_r + skirt_rear) / 2;
ptop   = pz0 + plate_t;                                // base top
ftop   = ptop + foot_t;                                // top of the parts' feet
pitch  = cell_face + wall_face;
col_dx = pitch * sqrt(3) / 2;
// base outline: 80 wide, tapering to 64 at the nose, notch at the rear for the spur
outline_pts = [[-100, -40], [40, -40], [100, -32], [100, 32], [40, 40], [-100, 40],
               [-100, y_spur + 9], [x_r + 19, y_spur + 9], [x_r + 19, y_spur - 9], [-100, y_spur - 9]];
skirt_notch = [[x_r + 21, y_spur - 10.5], [-200, y_spur + 10.5]];   // skirt steps round the spur notch

// rear: wheels on hubs whose extension runs against the bearing towers
tower_t = 6;
y_tower = track_r / 2 - w_r / 2 - hub_ext_r - tower_t / 2;        // tower centre across the car
mx = x_r + mesh * cos(mang); mz = D_r / 2 + mesh * sin(mang);     // motor axis

// fan stands on the base top in its mount; the servo hangs just above it
fan_pos  = [skirt_cx, fan_y];
fan_top  = ptop + fan_h;
z_link   = fan_top + servo_gap - 4;                    // horn height (spline 2 + horn 2 under the servo's output face)

// servo (upside down, output face at the bottom)
srv_z0 = z_link + 4;                                   // output face
srv_x0 = x_servo - 30; srv_y0 = y_servo - servo_case[1] / 2;      // case corner, shaft 10 mm from its front end
srv_cx = srv_x0 + servo_case[0] / 2;                   // case centre along the car
srv_tab_z = srv_z0 + servo_tab_height;                 // underside of the tabs = top of the tower legs
hd     = link_side == "out" ? 1 : -1;
y_link = y_servo + hd * r_horn;                        // drag link line
ack    = atan(y_kp / wb);                              // Ackermann arm angle

// mounting points: the base gets a solid boss with an insert at each one
pod_cells   = [cell_pos(-6, -2), cell_pos(-6, -1), cell_pos(-6, 0), cell_pos(-5, -2), cell_pos(-5, -1)];
spur_keep   = [[x_r - 19, y_spur - 4.5], [x_r + 19, y_spur + 4.5]];   // nothing low near the spur
beam_cells  = [cell_pos(6, -1), cell_pos(6, 0), cell_pos(6, 1), cell_pos(7, -2), cell_pos(7, 1)];
servo_cells = [cell_pos(-4, 2), cell_pos(0, 1), cell_pos(0, 2)];      // one behind the rear leg, two under the servo
pcb_cells   = [cell_pos(2, -1), cell_pos(2, 1), cell_pos(4, -1), cell_pos(4, 1)];   // 23.6 x 27.2 mm hole pattern
fan_r_mount = fan_d / 2 + 1.6 + boss_d / 2 + 1;       // fan mount screws round the fan
fan_cells   = [for (a = [0, 180, 300]) fan_pos + fan_r_mount * [cos(a), sin(a)]];   // clear of the servo tower foot
mounts = concat(pod_cells, beam_cells, servo_cells, pcb_cells, fan_cells);

// electronics and battery
pcb_z   = ptop + pcb_lift;
pcb_ctr = [pcb_x0 + pcb_size[0] / 2, 0];
esc_pos = [-51.5, -35];                               // fan ESC corner (taped down), right rear, between the pod and the fan mount
bat_x1  = x_r - bat_gap;                               // battery front face
bat_z0  = D_r / 2 + 13;                                // battery cradle top

// camera: same geometry as the bench cradle. The reference point is the holder's pivot axis, the PCB back sits
// cam_pcb_off in front of it along the view direction, and the PCB is shifted so the lens is on that axis.
// Header on the top edge, like on the bench, so the firmware flip settings stay the same.
pcb = 35; cam_plate_t = 2.5; cheek_t = 3;
cam_pcb_off = 7.0;   // holder: pcb_rest_z - pivot_z = 10.5 - 3.5
cam_lens_y  = 7.5;   // holder: lens centre from the PCB centre, away from the header
module cam_frame() translate([x_cam, 0, cam_z]) rotate([0, 90 + cam_tilt, 0]) translate([-cam_lens_y, 0, cam_pcb_off - cam_plate_t - 4]) children();
// a point of the camera frame in the car's (x, z) side view (same transform as cam_frame)
function cam_pt(q) = let(a = 90 + cam_tilt, l = q + [-cam_lens_y, 0, cam_pcb_off - cam_plate_t - 4])
    [x_cam + l[0] * cos(a) + l[2] * sin(a), cam_z - l[0] * sin(a) + l[2] * cos(a)];

// front: beam on the feet, knuckles pivot on M3 kingpin screws
z_beam = ftop;                                         // beam underside
beam_h = 4;
// steering: both knuckles turn by `steer` about their kingpins (parallel steer, close enough for clearances)
function rotz(v, a) = [v[0] * cos(a) - v[1] * sin(a), v[0] * sin(a) + v[1] * cos(a)];
function kp(s) = [x_f, s * y_kp];
function arm_tip(s) = kp(s) + rotz([-arm * cos(ack), -s * arm * sin(ack)], steer);
link_tip  = kp(1) + rotz([0, y_link - y_kp], steer);
horn_ang  = -hd * asin((link_tip[0] - x_f) / r_horn);  // wheel/servo ratio = r_horn / (y_kp - y_link)
horn_tip  = [x_servo, y_servo] + rotz([0, hd * r_horn], horn_ang);
module at_kingpin(s) translate([kp(s)[0], kp(s)[1], 0]) rotate(steer) translate(-[kp(s)[0], kp(s)[1], 0]) children();
