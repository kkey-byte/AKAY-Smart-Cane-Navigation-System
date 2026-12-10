const express=require('express');
const {randomBytes,scrypt}=require('node:crypto');
const deriveKey=require('node:util').promisify(scrypt);
const pool=require('../database/db');
const {usersTable}=require('../database/ensureUsersTable');
const {verifyFirebaseIdentity,requireVerifiedEmail,requireProfile}=require('../middleware/identity');
const firebase=require('../services/firebaseAdmin');
const {createPairingService}=require('../services/pairingService');
const {createEmailVerification}=require('../services/emailVerification');
const {createPasswordReset}=require('../services/passwordReset');
const {recordActivity}=require('../services/activityAudit');
const limit=createPairingService(pool,usersTable).limit;
const verification=createEmailVerification({auth:()=>firebase.auth(),limit});
const passwordReset=createPasswordReset({auth:()=>firebase.auth(),pool,usersTable,limit});
const router=express.Router();
// Also identifies the loaded route version on unauthenticated health probes.
router.use((_req,res,next)=>{res.set('X-Akay-Password-Change','v1');next();});
router.use((_req,res,next)=>{res.set('Cache-Control','no-store');next();});
router.post('/forgot-password',async(req,res)=>{
  try {
    await passwordReset(req.body?.email,req.ip??'unknown');
    return res.status(202).json({
      message:'If an AKAY account matches that email, you’ll receive a password reset link.',
    });
  } catch(error) {
    if(error.status===400) return res.status(400).json({code:error.code,message:error.message});
    if(error.status===429) {
      res.set('Retry-After','900');
      return res.status(429).json({code:'rate_limited',message:'Too many reset requests. Try again in 15 minutes.'});
    }
    return res.status(503).json({code:'password_reset_unavailable',message:'Password recovery is temporarily unavailable. Try again shortly.'});
  }
});
router.use(verifyFirebaseIdentity);
const columns='user_id,firebase_uid,name,email,role,phone,profile_picture,created_at,updated_at';
router.post('/change-password',requireVerifiedEmail,require('../services/changePassword')({
  pool,usersTable,firebase,
}));
router.post('/email-verification',requireProfile,async(req,res)=>{
  try {
    const result=await verification.send(req.firebase);
    if(result.status==='sent') {
      await recordActivity(pool,{actorId:req.actor.id,action:'verification_email_sent',module:'account',
        description:'The account requested a verification email.'});
    }
    return res.json(result);
  } catch(error) {
    if(error.status===429) {
      res.set('Retry-After','900');
      return res.status(429).json({code:'rate_limited',message:'Too many verification emails. Try again in 15 minutes.'});
    }
    if(error.status===403) {
      return res.status(403).json({code:'session_invalid',message:'Sign in again to verify your email.'});
    }
    return res.status(503).json({code:'verification_email_unavailable',message:'Verification email could not be sent. Try again shortly.'});
  }
});
router.post('/register',require('../middleware/validateProfile'),async(req,res)=>{
  const password=req.body?.password;
  if(typeof password!=='string' || password.length<6 || password.length>4096) return res.status(400).json({message:'Password must be between 6 and 4096 characters.'});
  const role=req.body?.role;
  if(!['caregiver','visually_impaired'].includes(role)) return res.status(400).json({message:'Recognized role required.'});
  if(!req.firebase.email || (req.body.firebase_uid && req.body.firebase_uid!==req.firebase.uid)) return res.status(403).json({message:'Firebase identity mismatch.'});
  try {
    const salt=randomBytes(16).toString('hex');
    const key=await deriveKey(password,salt,64,{N:131072,r:8,p:1,maxmem:256*1024*1024});
    // Store parameters and salt with the hash; never return credentials.
    const passwordHash=`scrypt$131072$8$1$${salt}$${key.toString('hex')}`;
    const result=await pool.query(`INSERT INTO ${usersTable()}(firebase_uid,email,role,name,phone,profile_picture,password)
      VALUES($1,$2,$3,$4,$5,$6,$7) ON CONFLICT(firebase_uid) DO NOTHING RETURNING ${columns}`,
      [req.firebase.uid,req.firebase.email.toLowerCase(),role,req.body.name||null,req.body.phone||null,req.body.profilePicture||req.body.profile_picture||null,passwordHash]);
    const user=result.rows[0]||(await pool.query(`SELECT ${columns} FROM ${usersTable()} WHERE firebase_uid=$1`,[req.firebase.uid])).rows[0];
    return res.status(200).json({user});
  } catch(error) {
    if(error.code==='23505') return res.status(409).json({message:'Account needs reconciliation. Registration cannot take over an existing email.'});
    return res.status(503).json({message:'Registration unavailable.'});
  }
});
router.post('/login',requireVerifiedEmail,async(req,res)=>{
  try {
    const result=await pool.query(`SELECT ${columns} FROM ${usersTable()} WHERE firebase_uid=$1`,[req.firebase.uid]);
    if(result.rows.length!==1) return res.status(404).json({message:'No linked account profile. Complete registration.'});
    if(!['caregiver','visually_impaired'].includes(result.rows[0].role)) return res.status(403).json({message:'Account role requires reconciliation.'});
    const user=result.rows[0];
    const authenticatedAt=req.firebase.auth_time;
    await recordActivity(pool,{actorId:user.user_id,actorRole:user.role,action:'signed_in',
      module:'account',description:'Signed in to AKAY.',
      eventKey:Number.isInteger(authenticatedAt)?`sign-in:${user.user_id}:${authenticatedAt}`:undefined});
    return res.json({user});
  } catch(_) {return res.status(503).json({message:'Account lookup unavailable.'});}
});
router.post('/logout',requireVerifiedEmail,requireProfile,async(req,res)=>{
  try {
    const authenticatedAt=req.firebase.auth_time;
    await recordActivity(pool,{actorId:req.actor.id,action:'signed_out',module:'account',
      description:'Requested sign-out from AKAY.',
      eventKey:Number.isInteger(authenticatedAt)?`sign-out:${req.actor.id}:${authenticatedAt}`:undefined});
    return res.status(204).end();
  } catch(_) {return res.status(503).json({message:'Sign-out activity could not be recorded.'});}
});
module.exports=router;
